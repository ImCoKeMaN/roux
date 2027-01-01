#!/bin/sh
set -eu

MUSTARDOS_TREE=$1
OUTPUT_DIR=$2
WORKSPACE=$3
MUOS_REPO_ROOT=$4
DEVICE_NAME=$5
ROOTFS_PLATFORM=$6
export MUOS_REPO_ROOT

SCRIPT_ROOT=$ROUX_ROOT/lib/release
IMAGE_TOOL=$SCRIPT_ROOT/image.py
. "$SCRIPT_ROOT/rootfs-tree.sh"
. "$SCRIPT_ROOT/settings.sh"
MUOS_PROJECT_CONF=$ROUX_ROOT/config
MUOS_LOCAL_CONF=$ROUX_ROOT/config
LOAD_SETTINGS
MUOS_VERSION=$ROUX_RELEASE_VERSION
MUOS_CODENAME=$ROUX_RELEASE_CODENAME
export MUOS_VERSION MUOS_CODENAME MUOS_PROJECT_CONF MUOS_LOCAL_CONF
SIZE=${ROUX_IMAGE_ROOTFS_SIZE:-$(PLATFORM_SETTING ROOTFS_SIZE "$ROOTFS_PLATFORM")}
MIN_FREE=${ROUX_IMAGE_ROOTFS_MIN_FREE:-$(PLATFORM_SETTING ROOTFS_MIN_FREE "$ROOTFS_PLATFORM")}

INTERNAL_REPO=$MUOS_REPO_ROOT/internal
ROOTFS_IMAGE=$ROOTFS_PLATFORM.img
DEVICE_PACKAGE=$(printf '%s' "$DEVICE_NAME" | tr '[:upper:]' '[:lower:]')
IMAGE_NAME=${ROUX_IMAGE_NAME_PREFIX:-MustardOS}_${DEVICE_NAME}_${MUOS_VERSION}_${MUOS_CODENAME}.img

EMULATED=${ROUX_IMAGE_EMULATED:-}
[ -n "$EMULATED" ] || [ -f "$WORKSPACE/base/$DEVICE_PACKAGE.img" ] || { echo "No base image for $DEVICE_NAME in $WORKSPACE/base" >&2; exit 1; }

trap 'exit 1' INT TERM HUP
if [ -z "${ROUX_IMAGE_STAGE:-}" ]; then
	mkdir -p "$OUTPUT_DIR"
	STAGE=$(mktemp -d "$OUTPUT_DIR/.image.XXXXXX")
	. "$ROUX_ROOT/lib/image/layers.sh"
	trap 'LAYERS_REMOVE "$STAGE"' EXIT
	if [ -z "$EMULATED" ] && LAYERS_WORK "$STAGE"; then
		LOWER=$MUSTARDOS_TREE
		if [ -n "${ROUX_IMAGE_BOARD_ROOTFS:-}" ] && [ -d "$ROUX_IMAGE_BOARD_ROOTFS" ]; then
			LOWER=$ROUX_IMAGE_BOARD_ROOTFS:$LOWER
		elif [ -z "${ROUX_IMAGE_KERNEL_DIR:-}" ] && [ -n "${ROUX_IMAGE_COOKBOOK:-}" ] && LAYERS_PLATFORM; then
			ROUX_IMAGE_LAYER=$LAYER
			LOWER=$LAYER/changes:$LOWER
			LAYERS_TIDY
		fi
		LAYERS_FOLDERS "$STAGE"
		ROUX_IMAGE_STAGE=$STAGE
		export ROUX_IMAGE_STAGE ROUX_IMAGE_LAYER
		LAYERS_ENTER "$STAGE" "$LOWER" sh "$0" "$@"
		exit
	fi
fi
STAGE=${ROUX_IMAGE_STAGE:-$STAGE}
LIBPACK_STORE=${ROUX_IMAGE_LAYER:-$STAGE}/pack
DEVICE_IMAGE=$STAGE/$DEVICE_PACKAGE.img
EXT4=$STAGE/rootfs.ext4
MOUNT_POINT=$STAGE/tree
OPT=$MOUNT_POINT/opt/muos

printf '\nBuilding %s\n' "$IMAGE_NAME"
[ -n "$EMULATED" ] || cp --reflink=auto "$WORKSPACE/base/$DEVICE_PACKAGE.img" "$DEVICE_IMAGE"
[ -n "${ROUX_IMAGE_STAGE:-}" ] || cp -a --reflink=auto "$MUSTARDOS_TREE" "$MOUNT_POINT"
if [ -n "${ROUX_IMAGE_BOARD_ROOTFS:-}" ] && [ -d "$ROUX_IMAGE_BOARD_ROOTFS" ]; then
	[ -n "${ROUX_IMAGE_STAGE:-}" ] || cp -a --reflink=auto --remove-destination "$ROUX_IMAGE_BOARD_ROOTFS/." "$MOUNT_POINT/"
	printf '\t- Added the board packages from %s\n' "$ROUX_IMAGE_BOARD_ROOTFS"
fi
if [ -z "${ROUX_IMAGE_LAYER:-}" ]; then
	mkdir -p "$LIBPACK_STORE"
	PREPARE_SYSTEM "$STAGE/init-source"
fi
INSTALL_DEVICE_TREE
for REQUIRED in init sbin/init bin/sh sbin/udevd ${ROUX_IMAGE_LOADER:?} opt/muos/script/init/sysinit opt/muos/frontend/module/muxfrontend; do
	[ -x "$MOUNT_POINT/$REQUIRED" ] || { echo "Missing boot executable /$REQUIRED" >&2; exit 1; }
done
if [ "${ROUX_IMAGE_LIBPACK:-yes}" = no ]; then
	rm -rf "$OPT/device/pack"
elif [ -f "$INTERNAL_REPO/share/conf/libpack.list" ]; then
	STAGE_PLATFORM_PACK "$OPT"
fi

git -C "$INTERNAL_REPO" rev-parse --short HEAD >"$STAGE/build.id"
cp "$STAGE/build.id" "$OPT/config/system/build"
printf '%s_%s\n' "$MUOS_VERSION" "$MUOS_CODENAME" >"$OPT/config/system/version"
if [ -n "${ROUX_IMAGE_KERNEL_DIR:-}" ]; then
	[ -f "$ROUX_IMAGE_KERNEL_DIR/boot/${ROUX_IMAGE_KERNEL_FILE:?}" ] || { echo "No Roux kernel in $ROUX_IMAGE_KERNEL_DIR" >&2; exit 1; }
	DEVICE_PACKAGE_DIR=$STAGE/package
	mkdir -p "$DEVICE_PACKAGE_DIR"
	[ ! -d "$ROUX_ROOT/device/$DEVICE_PACKAGE/files/package" ] || cp -a "$ROUX_ROOT/device/$DEVICE_PACKAGE/files/package/." "$DEVICE_PACKAGE_DIR/"
	cp -f "$ROUX_IMAGE_KERNEL_DIR/boot/$ROUX_IMAGE_KERNEL_FILE" "$DEVICE_PACKAGE_DIR/$ROUX_IMAGE_KERNEL_FILE"
	DEVICE_LOAD "$DEVICE_PACKAGE"
	(
		cd "$ROUX_IMAGE_KERNEL_DIR/boot"
		for BOOT_FILE in $(printf '%s\n' "$DEVICE_BOOT_FILES" | tr ' ' '\n' | cut -d: -f1); do
			[ ! -f "$BOOT_FILE" ] || [ -f "$DEVICE_PACKAGE_DIR/$BOOT_FILE" ] || cp "$BOOT_FILE" "$DEVICE_PACKAGE_DIR/"
		done
	)
	rm -f "$DEVICE_PACKAGE_DIR/SHA256SUMS.sig"
	(cd "$DEVICE_PACKAGE_DIR" && find . -maxdepth 1 -type f ! -name SHA256SUMS | sed 's|^\./||' | LC_ALL=C sort | xargs sha256sum >SHA256SUMS)
	export DEVICE_PACKAGE_DIR
	rm -rf "$OPT/device/package"
	cp -a "$DEVICE_PACKAGE_DIR" "$OPT/device/package"
	rm -rf "$MOUNT_POINT/lib/modules"
	cp -a "$ROUX_IMAGE_KERNEL_DIR/lib/modules" "$MOUNT_POINT/lib/modules"
	printf '\t- Using the Roux-built kernel %s and its modules\n' "$(ls "$MOUNT_POINT/lib/modules")"
	if [ -n "${ROUX_IMAGE_COOKBOOK:-}" ]; then
		python3 -I "$ROUX_ROOT/lib/build/cookbook.py" "${ROUX_RECIPE_CACHE:-}" modules "$ROUX_IMAGE_COOKBOOK" "$MOUNT_POINT"
	fi
fi
[ -n "${ROUX_IMAGE_LAYER:-}" ] || PREPARE_KERNEL_MODULES
[ -n "$EMULATED" ] || UPDATE_DEVICE_HEAD
MEDIA_FIT_LIST=$ROUX_ROOT/config/backgrounds.list
SCREEN_W=$(cat "$OPT/device/config/screen/width" 2>/dev/null) || SCREEN_W=
SCREEN_H=$(cat "$OPT/device/config/screen/height" 2>/dev/null) || SCREEN_H=
if [ -f "$MEDIA_FIT_LIST" ] && [ -n "$SCREEN_W" ] && [ -n "$SCREEN_H" ]; then
	[ -x "$ROUX_HOST/bin/pngfit" ] || { echo "pngfit is missing, so run ./roux build host-pngfit" >&2; exit 1; }
	sed -e 's/#.*//' "$MEDIA_FIT_LIST" | while read -r FIT_PATTERN FIT_ZOOM; do
		[ -n "$FIT_PATTERN" ] || continue
		for FIT_FILE in "$OPT/share/media/"$FIT_PATTERN; do
			[ -f "$FIT_FILE" ] || continue
			"$ROUX_HOST/bin/pngfit" "$SCREEN_W" "$SCREEN_H" "${FIT_ZOOM:-1}" "$FIT_FILE" >/dev/null || exit 1
		done
	done || { echo "Could not fit the media to ${SCREEN_W}x$SCREEN_H" >&2; exit 1; }
	printf '\t- Fitted backgrounds to the %sx%s screen\n' "$SCREEN_W" "$SCREEN_H"
fi
if [ -n "$EMULATED" ]; then
	ROOTFS_FS=" ROOTFS"
else
	python3 "$IMAGE_TOOL" resize "$DEVICE_IMAGE" "$((SIZE * 1048576))" >/dev/null
	MUOS_TREE_CACHE=${ROUX_IMAGE_LAYER:+$ROUX_IMAGE_LAYER/digests} sh "$SCRIPT_ROOT/stamp.sh" "$DEVICE_IMAGE" "$MOUNT_POINT" "$DEVICE_PACKAGE"
	ROOTFS_FS=$(python3 -I -c 'import json, sys; fs = json.load(open(sys.argv[1])).get("rootfs_filesystem", {}); print(fs.get("uuid", ""), fs.get("label", "ROOTFS"))' "$ROUX_ROOT/device/$DEVICE_PACKAGE/base/layout.json")
fi
ROOTFS_FEATURES=$(cat "$OPT/device/config/storage/ext4" 2>/dev/null) || ROOTFS_FEATURES=
if [ -z "$EMULATED" ] && [ "${ROUX_SHARE_FILES:-yes}" = yes ] && [ -n "${ROUX_IMAGE_PACKAGES:-}" ]; then
	ROUX_IMAGE_READAHEAD=no
	ROUX_IMAGE_MARKS=$STAGE/marks
	ROUX_IMAGE_SYSTEM=$MUSTARDOS_TREE
	[ -z "${ROUX_IMAGE_LAYER:-}" ] || ROUX_IMAGE_SYSTEM=$STAGE/system
	ROUX_IMAGE_PLATFORM=$ROOTFS_PLATFORM
	export ROUX_IMAGE_MARKS ROUX_IMAGE_SYSTEM ROUX_IMAGE_PLATFORM
fi
[ "${ROUX_IMAGE_READAHEAD:-no}" = no ] || python3 -I "$ROUX_ROOT/lib/build/readahead.py" tree "$MOUNT_POINT" || :
sh "$ROUX_ROOT/lib/image/rootfs-ext4.sh" "$MOUNT_POINT" "$EXT4" "$SIZE" "${ROOTFS_FS%% *}" "${ROOTFS_FS#* }" "$ROOTFS_FEATURES"
CHECK_ROOTFS_FREE "$EXT4" "$MIN_FREE"
DEVICE_LOAD "$DEVICE_PACKAGE"
if [ -z "$EMULATED" ] && [ "$DEVICE_HIDE_ROOTFS" = yes ]; then
	printf 'hsqs' | dd of="$EXT4" bs=1 conv=notrunc status=none
	printf '\004\000' | dd of="$EXT4" bs=1 seek=28 conv=notrunc status=none
	printf '\t- Hid the root filesystem from filesystem detection\n'
fi
if [ -n "$EMULATED" ]; then
	mv -f "$EXT4" "$STAGE/$IMAGE_NAME"
else
	python3 "$IMAGE_TOOL" assemble "$DEVICE_IMAGE" "$EXT4" "$WORKSPACE/user/userdata.img" "$STAGE/$IMAGE_NAME" >/dev/null
fi
MANIFEST="$IMAGE_NAME.$(date -u +%Y%m%dT%H%M%SZ).$$.manifest.json"
python3 -I "$ROUX_ROOT/lib/image/image_manifest.py" snapshot "$MOUNT_POINT" "$MUSTARDOS_TREE.packages.tsv" "$IMAGE_NAME" "$STAGE/$MANIFEST"
mkdir -p "$WORKSPACE/shared/marks"
rm -f "$WORKSPACE/shared/marks/$IMAGE_NAME"
if [ -s "$STAGE/marks" ]; then
	ROOTFS_OFFSET=$(python3 "$IMAGE_TOOL" locate "$STAGE/$IMAGE_NAME" rootfs)
	awk -v offset="${ROOTFS_OFFSET%% *}" '{ printf "%.0f\n", $1 + offset }' "$STAGE/marks" >"$STAGE/marks.new"
	mv -f "$STAGE/marks.new" "$WORKSPACE/shared/marks/$IMAGE_NAME"
fi
mv -f "$STAGE/$IMAGE_NAME" "$OUTPUT_DIR/$IMAGE_NAME"
MANIFEST_DIR=$WORKSPACE/manifest
python3 -I "$ROUX_ROOT/lib/image/image_manifest.py" publish "$STAGE/$MANIFEST" "$MANIFEST_DIR" "$IMAGE_NAME" "$OUTPUT_DIR"
printf '\t- Image comparison manifest: %s/%s\n' "$MANIFEST_DIR" "$MANIFEST"
chmod 600 "$STAGE/build.id"
mv -f "$STAGE/build.id" "$WORKSPACE/var/build.id"
printf '\t- Wrote %s/%s\n' "$OUTPUT_DIR" "$IMAGE_NAME"
