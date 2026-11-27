#!/bin/sh
set -eu

SCRIPT_DIR=$(dirname "$0")
SCRIPT_DIR=$(CDPATH='' cd "$SCRIPT_DIR" && pwd)
REPO_ROOT=${MUOS_REPO_ROOT:?MUOS_REPO_ROOT is required}
MUOS_VERSION=${MUOS_VERSION:?MUOS_VERSION is required}
MUOS_CODENAME=${MUOS_CODENAME:?MUOS_CODENAME is required}
KEY_ROOT=${MUOS_RELEASE_KEYS:-$REPO_ROOT/signing}
SIGNING_KEY=${MUOS_SIGNING_KEY:-$KEY_ROOT/andromeda-ed25519-private.pem}
PUBLIC_KEY=${MUOS_PUBLIC_KEY:-$KEY_ROOT/andromeda-ed25519-public.pem}
IMAGE=${1:?disk image required}
ROOTFS=${2:?mounted rootfs required}
DEVICE=${3:?device package name required}
PACKAGE=$REPO_ROOT/internal/device/$DEVICE/package
MANIFEST_DIR=$ROOTFS/opt/muos/share/info/integrity
MANIFEST=$MANIFEST_DIR/manifest
SIGNATURE=$MANIFEST_DIR/manifest.sig
RELEASE_METADATA=$MANIFEST_DIR/release.txt
TREE_TOOL=$REPO_ROOT/internal/script/system/tegridy.sh
TREE_CACHE=${MUOS_TREE_CACHE:-}
KEY_ID=ce4940b1e85837b1

if [ ! -f "$SIGNING_KEY" ]; then
	printf 'Signing key not found: %s\n' "$SIGNING_KEY" >&2
	printf 'Set MUOS_SIGNING_KEY or MUOS_RELEASE_KEYS.\n' >&2
	exit 1
fi
[ -f "$PUBLIC_KEY" ] || { printf 'Public key not found: %s\n' "$PUBLIC_KEY" >&2; exit 1; }
[ -d "$PACKAGE" ] || { printf 'Device package not found: %s\n' "$PACKAGE" >&2; exit 1; }
[ -d "$ROOTFS/opt/muos" ] || { printf 'MustardOS rootfs not mounted at: %s\n' "$ROOTFS" >&2; exit 1; }

if ! (
	cd "$PACKAGE"
	sha256sum -c SHA256SUMS >/dev/null
); then
	printf 'Package checksum verification failed: %s\n' "$DEVICE" >&2
	exit 1
fi
if ! openssl pkeyutl -verify -rawin -pubin -inkey "$PUBLIC_KEY" \
	-in "$PACKAGE/SHA256SUMS" -sigfile "$PACKAGE/SHA256SUMS.sig" >/dev/null
then
	printf 'Package signature verification failed: %s\n' "$DEVICE" >&2
	exit 1
fi

ROOT_OFFSET=$(python3 "$SCRIPT_DIR/image.py" locate "$IMAGE" rootfs 2>/dev/null) || ROOT_OFFSET=
ROOT_OFFSET=${ROOT_OFFSET%% *}
case "$ROOT_OFFSET" in
	''|*[!0-9]*) printf 'Unable to find rootfs offset in %s\n' "$IMAGE" >&2; exit 1 ;;
esac

mkdir -p "$MANIFEST_DIR"
BUILD_ID=$(tr -d '\r\n' <"$ROOTFS/opt/muos/config/system/build" 2>/dev/null || printf unknown)
IMAGE_SOURCE_NAME=$(basename "$IMAGE")
IMAGE_STEM=MustardOS_$(printf '%s' "${IMAGE_SOURCE_NAME%.img}" | tr '[:lower:]' '[:upper:]')
IMAGE_NAME=${IMAGE_STEM}_${MUOS_VERSION}_${MUOS_CODENAME}.img
STAMP_TIME=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
ROOT_DEVICE=$(tr -d '\r\n' <"$ROOTFS/opt/muos/device/config/storage/root/dev")
case "$ROOT_DEVICE" in
	''|*[!A-Za-z0-9]*) printf 'Invalid root device name: %s\n' "$ROOT_DEVICE" >&2; exit 1 ;;
esac
BOOT_DEVICE=/dev/$ROOT_DEVICE

cat >"$RELEASE_METADATA" <<EOF
Release: $MUOS_VERSION $MUOS_CODENAME
Build: $BUILD_ID
Device: $DEVICE
Image: $IMAGE_NAME
Manifest format: 1
Signing key: $KEY_ID
Stamped: $STAMP_TIME
EOF

cat >"$MANIFEST" <<EOF
meta|format|1
meta|release|$MUOS_VERSION $MUOS_CODENAME
meta|build|$BUILD_ID
meta|device|$DEVICE
meta|image|$IMAGE_NAME
meta|signing_key|$KEY_ID
meta|boot_device|$BOOT_DEVICE
EOF

APPEND_TREE() {
	CATEGORY=$1
	RUNTIME_PATH=$2
	HOST_PATH=$3
	DIGEST=
	if [ "$CATEGORY" != device ] && [ -n "$TREE_CACHE" ] && [ -r "$TREE_CACHE" ]; then
		DIGEST=$(awk -F'|' -v CATEGORY="$CATEGORY" '$1 == CATEGORY { print $2; exit }' "$TREE_CACHE")
	fi
	if [ -z "$DIGEST" ]; then
		DIGEST=$(sh "$TREE_TOOL" --tree "$HOST_PATH")
		if [ "$CATEGORY" != device ] && [ -n "$TREE_CACHE" ]; then
			printf '%s|%s\n' "$CATEGORY" "$DIGEST" >>"$TREE_CACHE"
		fi
	fi
	printf 'tree|%s|%s|%s\n' "$CATEGORY" "$RUNTIME_PATH" "$DIGEST" >>"$MANIFEST"
}

APPEND_RAW() {
	CATEGORY=$1
	OFFSET=$2
	LENGTH=$3
	START_SECTOR=$((OFFSET / 512))
	END_SECTOR=$(((OFFSET + LENGTH + 511) / 512))
	SECTOR_COUNT=$((END_SECTOR - START_SECTOR))
	DIGEST=$(dd if="$IMAGE" bs=1M iflag=skip_bytes,count_bytes skip=$((START_SECTOR * 512)) \
		count=$((SECTOR_COUNT * 512)) 2>/dev/null | sha256sum)
	DIGEST=${DIGEST%% *}
	RECORD=$(printf 'raw|%s|%s|%s|%s' "$CATEGORY" "$START_SECTOR" "$SECTOR_COUNT" "$DIGEST")
	grep -F -x "$RECORD" "$MANIFEST" >/dev/null 2>&1 || printf '%s\n' "$RECORD" >>"$MANIFEST"
}

APPEND_COMPONENTS() {
	CATEGORY=$1
	shift
	FOUND=0
	for PATTERN in "$@"; do
		for COMPONENT in $(find "$PACKAGE" -type f -name "$PATTERN" -print | LC_ALL=C sort); do
			if OFFSET=$(python3 "$SCRIPT_DIR/component.py" "$IMAGE" "$COMPONENT" "$ROOT_OFFSET"); then
				LENGTH=$(stat -c '%s' "$COMPONENT")
				APPEND_RAW "$CATEGORY" "$OFFSET" "$LENGTH"
				FOUND=1
			fi
		done
	done
	[ "$FOUND" -eq 1 ]
}

APPEND_TREE scripts /opt/muos/script "$ROOTFS/opt/muos/script"
APPEND_TREE frontend /opt/muos/frontend "$ROOTFS/opt/muos/frontend"
APPEND_TREE device /opt/muos/device "$ROOTFS/opt/muos/device"
APPEND_TREE modules /lib/modules "$ROOTFS/lib/modules"
printf 'file|provenance|/opt/muos/share/info/integrity/release.txt|%s\n' \
	"$(sha256sum "$RELEASE_METADATA" | cut -d' ' -f1)" >>"$MANIFEST"

if ! APPEND_COMPONENTS kernel kernel.bin Image; then
	case "$DEVICE" in
		rk-pixel-2) APPEND_RAW kernel 16777216 67108864 ;;
		gcs-h36s) APPEND_RAW kernel 55574528 67108864 ;;
		mgx-zero28) APPEND_RAW kernel 37748736 15728640 ;;
		*) printf 'none|kernel|No separately measurable kernel component\n' >>"$MANIFEST" ;;
	esac
fi

if ! APPEND_COMPONENTS dtb '*.dtb'; then
	case "$DEVICE" in
		rk-g350-v) APPEND_RAW dtb 93368320 614400 ;;
		*) printf 'none|dtb|No separately measurable device tree\n' >>"$MANIFEST" ;;
	esac
fi

if ! APPEND_COMPONENTS ramdisk ramdisk.img; then
	case "$DEVICE" in
		gcs-h36s) APPEND_RAW ramdisk 55574528 67108864 ;;
		mgx-zero28) APPEND_RAW ramdisk 37748736 15728640 ;;
		*) printf 'none|ramdisk|No separate initial ramdisk in this image format\n' >>"$MANIFEST" ;;
	esac
fi

if ! APPEND_COMPONENTS bootloader u-boot.fex monitor.fex scp.fex uboot.img; then
	case "$DEVICE" in
		rg-vita-pro) APPEND_RAW bootloader 8388608 4194304 ;;
		*) APPEND_RAW bootloader 8388608 8388608 ;;
	esac
fi

if APPEND_COMPONENTS boot_resources boot_package.fex boot.ini extlinux.conf; then
	BOOT_RESOURCES_FOUND=1
else
	BOOT_RESOURCES_FOUND=0
fi
if [ "$DEVICE" = rg-vita-pro ]; then
	# The boot FAT contains the kernel's DTB copy, while the resource partition
	# contains U-Boot's copy. Sign both complete regions so a stale handover pair
	# cannot pass image verification again.
	APPEND_RAW boot_resources 29360128 67108864
	APPEND_RAW boot_resources 12582912 16777216
	BOOT_RESOURCES_FOUND=1
fi
[ "$BOOT_RESOURCES_FOUND" -eq 1 ] || \
	printf 'none|boot_resources|No separately measurable boot resources\n' >>"$MANIFEST"

openssl pkeyutl -sign -rawin -inkey "$SIGNING_KEY" -in "$MANIFEST" -out "$SIGNATURE"
[ "$(stat -c '%s' "$SIGNATURE")" -eq 64 ] || { printf 'Unexpected signature size\n' >&2; exit 1; }
chmod 0644 "$MANIFEST" "$SIGNATURE" "$RELEASE_METADATA"

printf '%s\t%s\t%s\n' "$DEVICE" "$KEY_ID" "$IMAGE_NAME"
