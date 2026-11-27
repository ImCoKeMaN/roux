#!/bin/sh

set -eu

[ "$#" -eq 4 ] || {
	printf 'Usage: %s UPDATE_ROOT INTERNAL_REPO EXTRA_REPO ARCHITECTURE\n' "$0" >&2
	exit 1
}

[ -d "$1" ] || { printf 'Missing %s\n' "$1" >&2; exit 1; }
UPDATE_ROOT=$(CDPATH='' cd -- "$1" && pwd -P)
INTERNAL_REPO=$2
EXTRA_REPO=$3
CORE_ARCHITECTURE=$4

case "$CORE_ARCHITECTURE" in
	aarch64 | armhf | x86_64 | x86 | riscv64) ;;
	*) printf 'Unsupported core architecture: %s\n' "$CORE_ARCHITECTURE" >&2; exit 1 ;;
esac

CORE_DEFINITION_SOURCE=$EXTRA_REPO/manifest/core
CORE_CATALOG_SOURCE=$EXTRA_REPO/data/manifest/$CORE_ARCHITECTURE.json
CORE_MANIFEST_DEST=$UPDATE_ROOT/opt/muos/share/info/manifest
[ -d "$CORE_DEFINITION_SOURCE" ] || { printf 'Missing %s\n' "$CORE_DEFINITION_SOURCE" >&2; exit 1; }
[ -f "$CORE_CATALOG_SOURCE" ] || { printf 'Missing %s\n' "$CORE_CATALOG_SOURCE" >&2; exit 1; }

VERSION_FILE="$UPDATE_ROOT/opt/muos/config/system/version"
BUILD_FILE="$UPDATE_ROOT/opt/muos/config/system/build"

EXCLUDE_DEVICES="gcs-h36s mgx-zero28 rg-vita-pro rk-pixel-2"
EXCLUDE_PACKAGE_FILES="ramdisk.img u-boot.fex"
PACKAGE_DEVICES="rg28xx-h rg34xx-h rg34xx-sp rg35xx-2024 rg35xx-h rg35xx-plus rg35xx-pro rg35xx-sp rg40xx-h rg40xx-v rgcubexx-h rgsp"
SRC_DEVICE_DIR="$INTERNAL_REPO/device"
DST_DEVICE_DIR="$UPDATE_ROOT/opt/device"

for TOOL in awk cmp cut find jq mktemp rsync sed sha256sum sort tr unzip zip; do
	command -v "$TOOL" >/dev/null 2>&1 || {
		printf 'Missing required tool: %s\n' "$TOOL" >&2
		exit 1
	}
done

[ -f "$VERSION_FILE" ] || { printf 'Missing %s\n' "$VERSION_FILE" >&2; exit 1; }
[ -f "$BUILD_FILE" ] || { printf 'Missing %s\n' "$BUILD_FILE" >&2; exit 1; }
[ -d "$SRC_DEVICE_DIR" ] || { printf 'Missing %s\n' "$SRC_DEVICE_DIR" >&2; exit 1; }

VERSION=$(cut -d '_' -f1 "$VERSION_FILE")
BUILD=$(tr -d '[:space:]' <"$BUILD_FILE")

case "$VERSION:$BUILD" in
	*[!A-Za-z0-9._:-]* | *::* | :* | *:)
		printf 'Version or build contains unsupported characters.\n' >&2
		exit 1
		;;
esac

ARCHIVE="MustardOS_${VERSION}_Patch_${BUILD}.muxupd"
ARCHIVE_PATH="$UPDATE_ROOT/$ARCHIVE"
WORK_DIR=$(mktemp -d "$UPDATE_ROOT/.update-build.XXXXXX")
TEMP_ARCHIVE="$WORK_DIR/$ARCHIVE"
TEMP_HASH="$WORK_DIR/hash.txt"
TEMP_MANIFEST="$WORK_DIR/manifest.sha256"

CLEANUP() {
	rm -rf "$WORK_DIR"
}

trap 'CLEANUP' EXIT HUP INT TERM

IN_LIST() {
	for EX in $2; do
		[ "$1" = "$EX" ] && return 0
	done
	return 1
}

COPY_DEVICE_PACKAGE() {
	IN_LIST "${1##*/}" "$PACKAGE_DEVICES" || return 0
	[ -f "$1/package/SHA256SUMS" ] || return 0
	mkdir -p "$2/package"

	for PACKAGE_FILE in "$1/package"/*; do
		[ -f "$PACKAGE_FILE" ] || continue
		IN_LIST "${PACKAGE_FILE##*/}" "$EXCLUDE_PACKAGE_FILES" && continue
		cp -p "$PACKAGE_FILE" "$2/package/"
	done
}

COPY_DEVICE_TREE() {
	rm -rf "$DST_DEVICE_DIR"
	mkdir -p "$DST_DEVICE_DIR"

	for ENTRY in "$SRC_DEVICE_DIR"/*; do
		[ -d "$ENTRY" ] || continue

		NAME=$(basename "$ENTRY")
		IN_LIST "$NAME" "$EXCLUDE_DEVICES" && continue
		mkdir -p "$DST_DEVICE_DIR/$NAME"

		(
			cd "$ENTRY" || exit 1
			find . -mindepth 1 \( -type d -name package -prune \) -o -print |
			while IFS= read -r PATHNAME; do
				SRC="$ENTRY/$PATHNAME"
				DST="$DST_DEVICE_DIR/$NAME/$PATHNAME"

				if [ -d "$SRC" ]; then
					mkdir -p "$DST"
				elif [ -f "$SRC" ]; then
					cp -p "$SRC" "$DST"
				fi
			done
		)

		COPY_DEVICE_PACKAGE "$ENTRY" "$DST_DEVICE_DIR/$NAME"
	done
}

PRUNE_DEVICE_PACKS() {
	PACK_DIR=$DST_DEVICE_DIR/common/pack
	[ -d "$PACK_DIR" ] || return 0
	IMAGE_CONF=${MUOS_PROJECT_CONF:-$(CDPATH='' cd "$(dirname "$0")/../.." && pwd)/config/release}/image.conf
	[ -f "$IMAGE_CONF" ] || return 0

	KEEP_PLATFORMS=
	while IFS='|' read -r PACK_PLATFORM PACK_DEVICE _; do
		case "$PACK_PLATFORM" in '' | '#'*) continue ;; esac
		PACK_DEVICE=$(printf '%s' "$PACK_DEVICE" | tr '[:upper:]' '[:lower:]')
		IN_LIST "$PACK_DEVICE" "$EXCLUDE_DEVICES" && continue
		IN_LIST "$PACK_PLATFORM" "$KEEP_PLATFORMS" || KEEP_PLATFORMS="$KEEP_PLATFORMS $PACK_PLATFORM"
	done <"$IMAGE_CONF"

	for PACK_FILE in "$PACK_DIR"/*; do
		[ -f "$PACK_FILE" ] || continue
		PACK_NAME=${PACK_FILE##*/}
		IN_LIST "${PACK_NAME%.*}" "$KEEP_PLATFORMS" || rm -f "$PACK_FILE"
	done
	printf '\t%d library packs for%s\n' "$(find "$PACK_DIR" -name '*.sqfs' | wc -l)" "$KEEP_PLATFORMS"
}

printf '\nUpdating Device Information\n'

COPY_DEVICE_TREE &
COPY_PID=$!

while kill -0 "$COPY_PID" 2>/dev/null; do
	printf '.'
	sleep 0.2
done

wait "$COPY_PID"
printf '\n'
PRUNE_DEVICE_PACKS
printf '\n'

printf 'Updating %s Core Definitions\n' "$CORE_ARCHITECTURE"
CORE_DEFINITION_COUNT=0
for CORE_DEFINITION in "$CORE_DEFINITION_SOURCE"/*/*.json; do
	[ -f "$CORE_DEFINITION" ] || continue
	jq -e '
		type == "object" and
		(.runtime == "libretro" or .runtime == "external" or .runtime == "pickles") and
		(.default | type == "string") and
		((if .runtime == "external" then .external else .libretro end)[.default] != null)
	' "$CORE_DEFINITION" >/dev/null || {
		printf 'Invalid core definition: %s\n' "$CORE_DEFINITION" >&2
		exit 1
	}
	CORE_DEFINITION_COUNT=$((CORE_DEFINITION_COUNT + 1))
done
[ "$CORE_DEFINITION_COUNT" -gt 0 ] || { printf 'No core definitions found in %s\n' "$CORE_DEFINITION_SOURCE" >&2; exit 1; }
jq -e --arg architecture "$CORE_ARCHITECTURE" '
	type == "object" and length > 0 and all(.[]; .architecture == $architecture)
' "$CORE_CATALOG_SOURCE" >/dev/null || {
	printf 'Invalid %s core catalogue: %s\n' "$CORE_ARCHITECTURE" "$CORE_CATALOG_SOURCE" >&2
	exit 1
}

mkdir -p "$CORE_MANIFEST_DEST/core"
rsync -a --delete "$CORE_DEFINITION_SOURCE/" "$CORE_MANIFEST_DEST/core/"
cp -p "$CORE_CATALOG_SOURCE" "$CORE_MANIFEST_DEST/manifest-$CORE_ARCHITECTURE.json"
cp -p "$CORE_CATALOG_SOURCE" "$CORE_MANIFEST_DEST/manifest.json"

rm -rf "$UPDATE_ROOT/opt/muos/share/libpack" "$UPDATE_ROOT/opt/muos/frontend/pack"
printf '\t%d definitions and %d catalogue entries\n\n' \
	"$CORE_DEFINITION_COUNT" "$(jq 'length' "$CORE_CATALOG_SOURCE")"

cd "$UPDATE_ROOT"
set --
for DIRECTORY in */; do
	[ -d "$DIRECTORY" ] || continue
	set -- "$@" "${DIRECTORY%/}"
done

[ "$#" -gt 0 ] || { printf 'No update payload directories were found.\n' >&2; exit 1; }

if find "$@" -mindepth 1 ! -type d ! -type f -print -quit | grep -q .; then
	printf 'Update payload contains a link or special file.\n' >&2
	exit 1
fi

find "$@" -type f \
	! -path 'opt/muos/share/core/*' \
	-print | LC_ALL=C sort | while IFS= read -r PAYLOAD_FILE; do
	sha256sum "$PAYLOAD_FILE"
done >"$TEMP_MANIFEST"

[ -s "$TEMP_MANIFEST" ] || { printf 'The update payload is empty.\n' >&2; exit 1; }

printf 'Creating Update Archive\n'

zip -qj9 "$TEMP_ARCHIVE" "$TEMP_MANIFEST"
ZIP_FAILED=$WORK_DIR/zip.failed
rm -f "$ZIP_FAILED"
{ zip -r9 -dc "$TEMP_ARCHIVE" "$@" -x 'opt/muos/share/core/*' || : >"$ZIP_FAILED"; } |
	awk '
		match($0, /^ *[0-9]+\/ *[0-9]+/) {
			split(substr($0, RSTART, RLENGTH), COUNT, "/")
			DONE = COUNT[1] + 1
			TOTAL = COUNT[1] + COUNT[2]
			PERCENT = int(DONE * 100 / TOTAL)
			if (PERCENT != LAST) {
				printf "\tArchiving update payload %d%% (%d/%d)\n", PERCENT, DONE, TOTAL
				LAST = PERCENT
				fflush()
			}
		}'
[ ! -e "$ZIP_FAILED" ] || { printf 'Unable to create the update archive\n' >&2; exit 1; }
printf '\n'

unzip -tqq "$TEMP_ARCHIVE"
unzip -q "$TEMP_ARCHIVE" -d "$WORK_DIR/verify"
(
	cd "$WORK_DIR/verify" || exit 1
	sha256sum -c manifest.sha256 >/dev/null
)

unzip -Z1 "$TEMP_ARCHIVE" | sed '/\/$/d; /^manifest\.sha256$/d' | LC_ALL=C sort >"$WORK_DIR/archive-files"
sed -n 's/^[0-9a-fA-F]\{64\} [ *]//p' "$TEMP_MANIFEST" | LC_ALL=C sort >"$WORK_DIR/manifest-files"
cmp -s "$WORK_DIR/archive-files" "$WORK_DIR/manifest-files" || {
	printf 'Archive payload does not match its manifest.\n' >&2
	exit 1
}

ARC_HASH=$(sha256sum "$TEMP_ARCHIVE" | cut -d ' ' -f1)
printf '%s  %s\n' "$ARC_HASH" "$ARCHIVE" >"$TEMP_HASH"

mv -f "$TEMP_ARCHIVE" "$ARCHIVE_PATH"
mv -f "$TEMP_HASH" "$UPDATE_ROOT/hash.txt"
rm -f "$ARCHIVE_PATH.sig"

printf 'Created: %s\nVersion: %s\nBuild:   %s\nHash:    %s\n\n' \
	"$ARCHIVE" "$(cat "$VERSION_FILE")" "$(cat "$BUILD_FILE")" "$ARC_HASH"
