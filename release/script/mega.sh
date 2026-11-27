#!/bin/sh

set -eu

SCRIPT_ROOT=$(CDPATH='' cd "$(dirname "$0")" && pwd)
. "$SCRIPT_ROOT/progress.sh"

MEGA_USER="$1"
MEGA_PASS="$2"
DIR="$3"
MEGA_PATH="$4"
IMG_EXT=".img.xz"
shift 4

[ -z "$DIR" ] || [ -z "$MEGA_PATH" ] && {
	printf "\nUsage: %s <MEGA_USER> <MEGA_PASS> <COMPRESS_DIRECTORY> <MEGA_PATH>\n" "$0"
	exit 1
}

if ! command -v mega-whoami >/dev/null 2>&1; then
	printf "Error: MEGAcmd not installed or missing 'mega-whoami'\n"
	exit 1
fi

TARGET_DIR=$DIR

[ -d "$TARGET_DIR" ] || {
	printf "\nError: Directory '%s' not found\n" "$TARGET_DIR"
	exit 1
}

FOUND=0

if ! mega-whoami >/dev/null 2>&1; then
	if [ -n "$MEGA_USER" ] && [ -n "$MEGA_PASS" ]; then
		mega-login "$MEGA_USER" "$MEGA_PASS"
	else
		printf "Error: Not logged into MEGA or MEGA_USER/MEGA_PASS not set\n"
		exit 1
	fi
fi

RETRY_FILES=
FAILED_FILES=
RETRY_DELAY=${UPLOAD_RETRY_DELAY:-60}

UPLOAD_FILE() {
	FILE=$1
	FILE_NAME=${FILE##*/}
	printf "\nUploading: %s (%s MiB)\n" "$FILE_NAME" "$(($(stat -c '%s' "$FILE") / 1024 / 1024))"
	PRINT_PROGRESS 0 100 "$FILE_NAME upload"
	UPLOAD_STARTED=$(date +%s)
	if mega-put "$FILE" "$MEGA_PATH"; then
		PRINT_PROGRESS 100 100 "$FILE_NAME uploaded"
		printf "Uploaded: %s in %ss\n" "$FILE_NAME" "$(($(date +%s) - UPLOAD_STARTED))"
		return 0
	fi
	printf "Upload failed: %s\n" "$FILE_NAME" >&2
	return 1
}

QUEUE_FILE() {
	FOUND=1
	UPLOAD_FILE "$1" && return 0
	printf "Will retry %s once the other uploads finish\n" "${1##*/}" >&2
	RETRY_FILES="${RETRY_FILES}${RETRY_FILES:+
}$1"
}

if [ "$#" -gt 0 ]; then
	for FILE in "$@"; do
		[ -f "$FILE" ] || {
			printf "Selected image not found: %s\n" "$FILE" >&2
			exit 1
		}
		QUEUE_FILE "$FILE"
	done
else
	for FILE in "$TARGET_DIR"/*"$IMG_EXT"; do
		[ -f "$FILE" ] || continue
		QUEUE_FILE "$FILE"
	done
fi

[ "$FOUND" -eq 0 ] && {
	printf "No compressed images (%s) found in '%s'\n" "$IMG_EXT" "$TARGET_DIR"
	exit 1
}

if [ -n "$RETRY_FILES" ]; then
	printf "\nRetrying failed uploads in %s seconds\n" "$RETRY_DELAY"
	sleep "$RETRY_DELAY"
	RETRY_OLD_IFS=$IFS
	IFS='
'
	for FILE in $RETRY_FILES; do
		IFS=$RETRY_OLD_IFS
		UPLOAD_FILE "$FILE" || FAILED_FILES="${FAILED_FILES}${FAILED_FILES:+
}$FILE"
	done
	IFS=$RETRY_OLD_IFS
fi

[ -z "$FAILED_FILES" ] || {
	printf "\nUploads that failed after a retry:\n" >&2
	printf '%s\n' "$FAILED_FILES" | sed 's|.*/|\tUpload failed after retry: |' >&2
	printf "hash.txt was not uploaded\n" >&2
	exit 1
}

HASH_FILE=${UPLOAD_HASH_FILE:-$TARGET_DIR/hash.txt}
[ -f "$HASH_FILE" ] || {
	printf "SHA-256 manifest not found: %s\n" "$HASH_FILE" >&2
	exit 1
}
if ! UPLOAD_FILE "$HASH_FILE"; then
	printf "Retrying hash.txt in %s seconds\n" "$RETRY_DELAY"
	sleep "$RETRY_DELAY"
	UPLOAD_FILE "$HASH_FILE" || {
		printf "\tUpload failed after retry: %s\n" "${HASH_FILE##*/}" >&2
		exit 1
	}
fi

printf "\n"
