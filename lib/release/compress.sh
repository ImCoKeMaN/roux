#!/bin/sh
set -eu

SCRIPT_DIR=$(CDPATH='' cd "$(dirname "$0")" && pwd)
. "$SCRIPT_DIR/device.sh"
. "$SCRIPT_DIR/../run/instance.sh"

STAGING_DIR=
OUTPUT_TEMP=
HASH_TEMP=
CHECKSUM_TEMP=
CHECKSUM_SORTED=
DIGEST_TEMP=
FAIL_MARKER=

CLEAN_UP() {
	EXIT_STATUS=$?
	trap - EXIT HUP INT TERM
	rm -f "$OUTPUT_TEMP" "$HASH_TEMP" "$CHECKSUM_TEMP" "$CHECKSUM_SORTED" "$DIGEST_TEMP" "$FAIL_MARKER"
	[ -z "$STAGING_DIR" ] || rmdir "$STAGING_DIR"
	exit "$EXIT_STATUS"
}

CANCELLED() {
	printf 'Warning: compression cancelled, removing partial files\n' >&2
	exit 130
}

trap CLEAN_UP EXIT
trap CANCELLED HUP INT TERM

REQUIRE_COMMANDS() {
	for COMMAND_NAME in "$@"; do
		command -v "$COMMAND_NAME" >/dev/null 2>&1 || {
			printf "Error: the %s command is missing\n" "$COMMAND_NAME" >&2
			exit 1
		}
	done
}

SAY() {
	printf '>>> %s\n' "$*"
	ROUX_EVENT ">>> $*"
}

TIME_LEFT() {
	[ "$MIB_DONE" -gt 0 ] || return 0
	MINUTES=$(((($(date +%s) - STARTED) * (MIB_TOTAL - MIB_DONE) / MIB_DONE + 59) / 60))
	if [ "$MINUTES" -ge 60 ]; then
		printf ', about %s h %s min left' $((MINUTES / 60)) $((MINUTES % 60))
	else
		printf ', about %s min left' "$MINUTES"
	fi
}

UPDATE_CHECKSUM() {
	CHECKSUM_FILE=$1
	CHECKSUM_PREFIX=$2
	CHECKSUM_OLD=$3
	CHECKSUM_NAME=$4
	CHECKSUM_VALUE=$5
	CHECKSUM_TEMP=$(mktemp "$COMPRESS_DIR/.checksums.XXXXXX")
	CHECKSUM_SORTED=$(mktemp "$COMPRESS_DIR/.checksums.XXXXXX")
	if [ -f "$CHECKSUM_FILE" ]; then
		while read -r OLD_DIGEST OLD_NAME; do
			case "$OLD_NAME" in "$CHECKSUM_PREFIX"[0-9]* | "$CHECKSUM_OLD"[0-9]*) continue ;; esac
			if [ ! -f "$COMPRESS_DIR/$OLD_NAME" ]; then
				printf 'Warning: omitting missing archive %s from checksums\n' "$OLD_NAME" >&2
				continue
			fi
			printf '%s  %s\n' "$OLD_DIGEST" "$OLD_NAME"
		done <"$CHECKSUM_FILE" >"$CHECKSUM_TEMP"
	fi
	printf '%s  %s\n' "$CHECKSUM_VALUE" "$CHECKSUM_NAME" >>"$CHECKSUM_TEMP"
	LC_ALL=C sort -k2,2 "$CHECKSUM_TEMP" >"$CHECKSUM_SORTED"
	chmod 0644 "$CHECKSUM_SORTED"
	mv "$CHECKSUM_SORTED" "$CHECKSUM_FILE"
	CHECKSUM_SORTED=
	rm -f "$CHECKSUM_TEMP"
	CHECKSUM_TEMP=
}

[ "$#" -ge 3 ] || {
	printf "Usage: %s COMPRESS_DIRECTORY BUILD_ID_FILE DEVICE_IMAGE...\n" "$0" >&2
	exit 1
}

COMPRESS_DIR=$1
BUILD_ID_FILE=$2
shift 2
COMPRESS_LEVEL=${COMPRESS_LEVEL:-6}
RELEASE_ASSET_LIMIT=${RELEASE_ASSET_LIMIT:-2147483648}
OVERSIZED=
COMPRESS_JOBS=${COMPRESS_JOBS:-$(nproc 2>/dev/null || printf '4')}
COMPRESS_PLACE=${COMPRESS_PLACE:-}
COMPRESS_BAR=${COMPRESS_BAR:-yes}
COMPRESS_MEMORY=${COMPRESS_MEMORY:-60}
COMPRESS_STORE=${COMPRESS_STORE:-}
MUOS_VERSION=${MUOS_VERSION:?MUOS_VERSION is required}

case "$COMPRESS_LEVEL" in [1-9]) ;; *) printf 'Error: compression level must be between 1 and 9\n' >&2; exit 1 ;; esac
case "$COMPRESS_JOBS" in ''|*[!0-9]*|0) printf 'Error: compression jobs must be a positive integer\n' >&2; exit 1 ;; esac
case "$RELEASE_ASSET_LIMIT" in ''|*[!0-9]*) printf 'Error: release asset limit must be a byte count\n' >&2; exit 1 ;; esac
[ -r "$BUILD_ID_FILE" ] || { printf "Error: build ID not found: %s\n" "$BUILD_ID_FILE" >&2; exit 1; }
BUILD_ID=$(tr -d '\r\n' <"$BUILD_ID_FILE")
case "$BUILD_ID" in ''|*[!A-Za-z0-9._-]*) printf 'Error: invalid build ID\n' >&2; exit 1 ;; esac

REQUIRE_COMMANDS flock cp dirname mktemp pv sha256sum sort stat tee xz
mkdir -p "$COMPRESS_DIR"
exec 9<"$COMPRESS_DIR"
CHECKSUM_FILE=$COMPRESS_DIR/SHA256SUMS
HASH_FILE=$COMPRESS_DIR/hash.txt

MIB_TOTAL=0
for IMAGE_PATH in "$@"; do
	[ -f "$IMAGE_PATH" ] || { printf "Error: image not found: %s\n" "$IMAGE_PATH" >&2; exit 1; }
	MIB_TOTAL=$((MIB_TOTAL + $(stat -c '%s' "$IMAGE_PATH") / 1048576))
done
MIB_DONE=0
IMAGE_NUMBER=0
STARTED=$(date +%s)

[ -n "$COMPRESS_PLACE" ] || printf 'Compressing release images with build ID %s\n\n' "$BUILD_ID"
for IMAGE_PATH in "$@"; do
	IMAGE_NUMBER=$((IMAGE_NUMBER + 1))
	IMAGE_NAME=${IMAGE_PATH##*/}
	[ "${IMAGE_NAME%.img}" != "$IMAGE_NAME" ] || { printf "Error: expected an .img file: %s\n" "$IMAGE_PATH" >&2; exit 1; }
	IMAGE_DEVICE=${IMAGE_NAME#*_}
	IMAGE_DEVICE=${IMAGE_DEVICE%%_*}
	DEVICE_LOAD "$(printf '%s' "$IMAGE_DEVICE" | tr '[:upper:]' '[:lower:]')"
	IMAGE_TITLE=$(printf '%s' "${DEVICE_TITLE:-$IMAGE_DEVICE}" | tr ' ' '-')
	case "$IMAGE_TITLE" in *[!A-Za-z0-9.-]*) printf 'Error: DEVICE_TITLE of %s must use only letters, numbers, spaces, dots or hyphens\n' "$IMAGE_DEVICE" >&2; exit 1 ;; esac
	IMAGE_STEM=${IMAGE_NAME%%_*}_${IMAGE_TITLE}_
	IMAGE_OLD=${IMAGE_NAME%%_*}_${IMAGE_DEVICE}_
	OUTPUT_NAME=$IMAGE_STEM${MUOS_VERSION}_$BUILD_ID.img.xz
	OUTPUT_PATH=$COMPRESS_DIR/$OUTPUT_NAME
	STAGING_DIR=$(mktemp -d "$COMPRESS_DIR/.image.XXXXXX")
	OUTPUT_TEMP=$STAGING_DIR/$OUTPUT_NAME
	DIGEST_TEMP=$(mktemp "$COMPRESS_DIR/.digest.XXXXXX")
	FAIL_MARKER=$DIGEST_TEMP.failed

	IMAGE_MIB=$(( $(stat -c '%s' "$IMAGE_PATH") / 1024 / 1024 ))
	IMAGE_STARTED=$(date +%s)
	[ -n "$COMPRESS_PLACE" ] || SAY "Progress: $((IMAGE_NUMBER - 1)) of $# images, compressing$(TIME_LEFT)"
	SAY "Compressing $IMAGE_DEVICE (${COMPRESS_PLACE:-$IMAGE_NUMBER of $#})"
	if [ -n "$COMPRESS_STORE" ]; then
		python3 -I "$SCRIPT_DIR/pack.py" "$IMAGE_PATH" "$OUTPUT_TEMP" "$COMPRESS_STORE/marks/$IMAGE_NAME" "$COMPRESS_STORE/blocks" \
			"$COMPRESS_LEVEL" "$COMPRESS_JOBS" "$COMPRESS_MEMORY" "$COMPRESS_BAR" "${COMPRESS_KEEP:-14}" >"$DIGEST_TEMP" || : >"$FAIL_MARKER"
	else
		# Hash the compressed stream while it is written instead of reading the whole file back afterwards
		# A pipeline only reports its last command, so each earlier stage records its own failure
		{ if [ "$COMPRESS_BAR" = yes ]; then pv -f -i 2 -bep --width 75 "$IMAGE_PATH"; else pv -q "$IMAGE_PATH"; fi || : >"$FAIL_MARKER"; } |
			{ xz "-$COMPRESS_LEVEL" -T "$COMPRESS_JOBS" "--memlimit-compress=$COMPRESS_MEMORY%" -c || : >"$FAIL_MARKER"; } |
			{ tee "$OUTPUT_TEMP" || : >"$FAIL_MARKER"; } | sha256sum >"$DIGEST_TEMP"
	fi
	if [ -e "$FAIL_MARKER" ]; then
		printf "Error: compression failed for %s\n" "$OUTPUT_NAME" >&2
		exit 1
	fi
	IFS=' ' read -r CHECKSUM_VALUE _ <"$DIGEST_TEMP"
	rm -f "$DIGEST_TEMP"
	DIGEST_TEMP=
	case "$CHECKSUM_VALUE" in
		[0-9a-f][0-9a-f]*) ;;
		*) printf "Error: unable to hash %s\n" "$OUTPUT_NAME" >&2; exit 1 ;;
	esac

	OUTPUT_SIZE=$(stat -c '%s' "$OUTPUT_TEMP")
	chmod 0644 "$OUTPUT_TEMP"
	# Compress independently, then take the lock before updating the shared release files.
	flock -x 9
	mv "$OUTPUT_TEMP" "$OUTPUT_PATH"
	OUTPUT_TEMP=
	rmdir "$STAGING_DIR"
	STAGING_DIR=
	for STALE_PATH in "$COMPRESS_DIR/$IMAGE_STEM"[0-9]*.img.xz "$COMPRESS_DIR/$IMAGE_OLD"[0-9]*_*.img.gz "$COMPRESS_DIR/$IMAGE_OLD"[0-9]*_*.img.xz; do
		[ ! -e "$STALE_PATH" ] || [ "$STALE_PATH" = "$OUTPUT_PATH" ] || rm -f "$STALE_PATH"
	done
	UPDATE_CHECKSUM "$CHECKSUM_FILE" "$IMAGE_STEM" "$IMAGE_OLD" "$OUTPUT_NAME" "$CHECKSUM_VALUE"
	HASH_TEMP=$(mktemp "$COMPRESS_DIR/.hash.XXXXXX")
	cp "$CHECKSUM_FILE" "$HASH_TEMP"
	chmod 0644 "$HASH_TEMP"
	mv "$HASH_TEMP" "$HASH_FILE"
	HASH_TEMP=
	flock -u 9
	MIB_DONE=$((MIB_DONE + IMAGE_MIB))
	SAY "Compressed $IMAGE_DEVICE in $(($(date +%s) - IMAGE_STARTED))s, $IMAGE_MIB MiB to $((OUTPUT_SIZE / 1024 / 1024)) MiB"
	printf '%s  %s\n\n' "$CHECKSUM_VALUE" "$OUTPUT_NAME"
	if [ "$OUTPUT_SIZE" -ge "$RELEASE_ASSET_LIMIT" ]; then
		printf 'Warning: %s is larger than the release asset limit of %s MiB\n\n' "$OUTPUT_NAME" $((RELEASE_ASSET_LIMIT / 1024 / 1024)) >&2
		OVERSIZED="${OVERSIZED}${OVERSIZED:+ }$OUTPUT_NAME"
	fi
done
if [ -z "$COMPRESS_PLACE" ]; then
	SAY "Progress: $# of $# images, compressed"
	printf 'SHA-256 manifest: %s\n' "$HASH_FILE"
	printf 'Compression complete: %s\n' "$COMPRESS_DIR"
fi
[ -z "$OVERSIZED" ] || printf 'Warning: over the release asset limit: %s\n' "$OVERSIZED" >&2
