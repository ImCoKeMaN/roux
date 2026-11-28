#!/bin/sh
set -eu

SCRIPT_DIR=$(dirname "$0")
SCRIPT_DIR=$(CDPATH='' cd "$SCRIPT_DIR" && pwd)
IMAGE_TOOL=$SCRIPT_DIR/image.py
REPO_ROOT=${MUOS_REPO_ROOT:?MUOS_REPO_ROOT is required}
KEY_ROOT=${MUOS_RELEASE_KEYS:-$REPO_ROOT/signing}
PUBLIC_KEY=${MUOS_PUBLIC_KEY:-$KEY_ROOT/andromeda-ed25519-public.pem}
TREE_TOOL=$REPO_ROOT/internal/script/system/tegridy.sh
MOUNT_POINT=
MOUNTED=0
LOOP_DEVICE=

CLEAN_UP() {
	EXIT_STATUS=$?
	trap - EXIT HUP INT TERM
	if [ "$MOUNTED" -eq 1 ]; then
		umount "$MOUNT_POINT" >/dev/null 2>&1 || true
	elif [ "$MOUNTED" -eq 2 ]; then
		fusermount -u "$MOUNT_POINT" >/dev/null 2>&1 || true
	fi
	[ -z "$LOOP_DEVICE" ] || losetup -d "$LOOP_DEVICE" >/dev/null 2>&1 || true
	[ -z "$MOUNT_POINT" ] || rmdir "$MOUNT_POINT" >/dev/null 2>&1 || true
	exit "$EXIT_STATUS"
}

FAIL() {
	printf 'Integrity verification failed: %s\n' "$*" >&2
	exit 1
}

TREE_DIGEST() {
	sh "$TREE_TOOL" --tree "$1"
}

VERIFY_SCRIPT_HASHES() {
	VERIFY_LIBRARY=$MOUNT_POINT/opt/muos/frontend/lib/libmuxcom.so
	[ -f "$VERIFY_LIBRARY" ] || FAIL "frontend verification library is missing"
	VERIFY_COUNT=0
	VERIFY_EXPECT_PATH=
	while IFS= read -r VERIFY_VALUE; do
		case "$VERIFY_VALUE" in
			/opt/muos/script/*)
				VERIFY_EXPECT_PATH=$VERIFY_VALUE
				;;
			[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f])
				[ -n "$VERIFY_EXPECT_PATH" ] || continue
				VERIFY_FILE=$MOUNT_POINT$VERIFY_EXPECT_PATH
				[ -f "$VERIFY_FILE" ] || FAIL "embedded script target is missing: $VERIFY_EXPECT_PATH"
				VERIFY_ACTUAL=$(xxhsum <"$VERIFY_FILE")
				VERIFY_ACTUAL=${VERIFY_ACTUAL%% *}
				[ "$VERIFY_ACTUAL" = "$VERIFY_VALUE" ] || FAIL "embedded script hash differs: $VERIFY_EXPECT_PATH"
				VERIFY_COUNT=$((VERIFY_COUNT + 1))
				VERIFY_EXPECT_PATH=
				;;
			*) VERIFY_EXPECT_PATH= ;;
		esac
	done <<EOF
$(strings "$VERIFY_LIBRARY")
EOF
	[ "$VERIFY_COUNT" -gt 0 ] || FAIL "frontend contains no embedded script verification data"
}

VERIFY_IMAGE() {
	IMAGE=$1
	PARTITION=$2
	[ -f "$IMAGE" ] || FAIL "image not found: $IMAGE"
	case "$PARTITION" in ''|*[!0-9]*) FAIL "invalid rootfs partition: $PARTITION" ;; esac

	LAYOUT=$(python3 "$IMAGE_TOOL" locate "$IMAGE" "$PARTITION") || FAIL "unable to locate partition $PARTITION in $IMAGE"
	[ "$LAYOUT" = "$(python3 "$IMAGE_TOOL" locate "$IMAGE" rootfs)" ] || FAIL "partition $PARTITION is not the rootfs partition in $(basename "$IMAGE")"
	OFFSET=${LAYOUT%% *}
	PARTITION_SIZE=${LAYOUT##* }
	[ "$(stat -c '%s' "$IMAGE")" -eq "$(python3 "$IMAGE_TOOL" size "$IMAGE")" ] || FAIL "$(basename "$IMAGE") is not a complete disk image"
	MOUNT_POINT=$(mktemp -d)
	if [ "$(id -u)" -ne 0 ]; then
		command -v fuse2fs >/dev/null 2>&1 || FAIL "verifying without root needs fuse2fs"
		fuse2fs -o ro,fakeroot,offset="$OFFSET" "$IMAGE" "$MOUNT_POINT" >/dev/null 2>&1 || FAIL "unable to mount $(basename "$IMAGE")"
		MOUNTED=2
	else
		ASSOCIATED_LOOPS=$(losetup --associated "$IMAGE" --noheadings --output NAME)
		[ -z "$ASSOCIATED_LOOPS" ] || FAIL "image is already mapped by $(printf '%s' "$ASSOCIATED_LOOPS" | tr '\n' ' ')"
		LOOP_DEVICE=$(losetup --find --show --nooverlap --read-only --offset "$OFFSET" --sizelimit "$PARTITION_SIZE" "$IMAGE") ||
			FAIL "unable to map $(basename "$IMAGE") partition $PARTITION"
		mount -o ro "$LOOP_DEVICE" "$MOUNT_POINT" || FAIL "unable to mount $(basename "$IMAGE")"
		MOUNTED=1
	fi

	INTEGRITY_DIR=$MOUNT_POINT/opt/muos/share/info/integrity
	MANIFEST=$INTEGRITY_DIR/manifest
	SIGNATURE=$INTEGRITY_DIR/manifest.sig
	[ -f "$MANIFEST" ] || FAIL "release manifest is missing from $(basename "$IMAGE")"
	[ -f "$SIGNATURE" ] || FAIL "release signature is missing from $(basename "$IMAGE")"
	openssl pkeyutl -verify -rawin -pubin -inkey "$PUBLIC_KEY" \
		-in "$MANIFEST" -sigfile "$SIGNATURE" >/dev/null || FAIL "release signature is invalid in $(basename "$IMAGE")"

	while IFS='|' read -r RECORD_TYPE CATEGORY FIELD_A FIELD_B FIELD_C; do
		case "$RECORD_TYPE" in
			meta | none | '') ;;
			tree)
				ACTUAL=$(TREE_DIGEST "$MOUNT_POINT$FIELD_A") || ACTUAL=
				if [ -z "$ACTUAL" ] || [ "$ACTUAL" != "$FIELD_B" ]; then
					FAIL "$CATEGORY tree differs in $(basename "$IMAGE")"
				fi
				;;
			file)
				[ -f "$MOUNT_POINT$FIELD_A" ] || FAIL "$CATEGORY file is missing in $(basename "$IMAGE")"
				ACTUAL=$(sha256sum "$MOUNT_POINT$FIELD_A")
				ACTUAL=${ACTUAL%% *}
				[ "$ACTUAL" = "$FIELD_B" ] || FAIL "$CATEGORY file differs in $(basename "$IMAGE")"
				;;
			raw)
				[ $(((FIELD_A + FIELD_B) * 512)) -le "$OFFSET" ] || FAIL "$CATEGORY boot component lies inside the rootfs of $(basename "$IMAGE")"
				ACTUAL=$(dd if="$IMAGE" bs=512 skip="$FIELD_A" count="$FIELD_B" 2>/dev/null | sha256sum)
				ACTUAL=${ACTUAL%% *}
				[ "$ACTUAL" = "$FIELD_C" ] || FAIL "$CATEGORY boot component differs in $(basename "$IMAGE")"
				;;
			*) FAIL "unknown manifest record '$RECORD_TYPE' in $(basename "$IMAGE")" ;;
		esac
	done <"$MANIFEST"

	DEVICE_PACKAGE_ROOT=$MOUNT_POINT/opt/muos/device/package
	[ -f "$DEVICE_PACKAGE_ROOT/SHA256SUMS" ] || FAIL "device package checksum manifest is missing in $(basename "$IMAGE")"
	[ -f "$DEVICE_PACKAGE_ROOT/SHA256SUMS.sig" ] || FAIL "device package signature is missing in $(basename "$IMAGE")"
	(cd "$DEVICE_PACKAGE_ROOT" && sha256sum -c SHA256SUMS >/dev/null) || FAIL "device package checksum differs in $(basename "$IMAGE")"
	openssl pkeyutl -verify -rawin -pubin -inkey "$PUBLIC_KEY" \
		-in "$DEVICE_PACKAGE_ROOT/SHA256SUMS" -sigfile "$DEVICE_PACKAGE_ROOT/SHA256SUMS.sig" >/dev/null ||
		FAIL "device package signature is invalid in $(basename "$IMAGE")"

	VERIFY_SCRIPT_HASHES
	if [ "$MOUNTED" -eq 2 ]; then
		fusermount -u "$MOUNT_POINT"
	else
		umount "$MOUNT_POINT"
		losetup -d "$LOOP_DEVICE"
	fi
	MOUNTED=0
	LOOP_DEVICE=
	rmdir "$MOUNT_POINT"
	MOUNT_POINT=
	printf 'Verified %s\n' "$(basename "$IMAGE")"
}

[ -f "$PUBLIC_KEY" ] || FAIL "public key is missing: $PUBLIC_KEY"
[ -x "$TREE_TOOL" ] || FAIL "tree verifier is missing: $TREE_TOOL"
command -v awk >/dev/null 2>&1 || FAIL "awk is required"
command -v dd >/dev/null 2>&1 || FAIL "dd is required"
if [ "$(id -u)" -eq 0 ]; then
	command -v losetup >/dev/null 2>&1 || FAIL "losetup is required"
	command -v mount >/dev/null 2>&1 || FAIL "mount is required"
fi
command -v openssl >/dev/null 2>&1 || FAIL "openssl is required"
command -v python3 >/dev/null 2>&1 || FAIL "python3 is required"
command -v stat >/dev/null 2>&1 || FAIL "stat is required"
command -v sha256sum >/dev/null 2>&1 || FAIL "sha256sum is required"
command -v strings >/dev/null 2>&1 || FAIL "strings is required"
[ "$(id -u)" -ne 0 ] || command -v umount >/dev/null 2>&1 || FAIL "umount is required"
command -v xxhsum >/dev/null 2>&1 || FAIL "xxhsum is required"

if [ "$#" -eq 0 ] || [ $(( $# % 2 )) -ne 0 ]; then
	printf 'Usage: %s IMAGE PARTITION [IMAGE PARTITION...]\n' "$0" >&2
	exit 2
fi

trap CLEAN_UP EXIT HUP INT TERM
while [ "$#" -gt 0 ]; do
	VERIFY_IMAGE "$1" "$2"
	shift 2
done
trap - EXIT HUP INT TERM

printf 'All image integrity checks passed.\n'
