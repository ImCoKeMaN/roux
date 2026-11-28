#!/bin/sh
set -eu

MUSTARDOS_TREE=$1
OUTPUT_DIR=$2
WORKSPACE=$3
MUOS_REPO_ROOT=$4
DEVICE_NAME=$5
ROOTFS_PLATFORM=$6
export MUOS_REPO_ROOT

SCRIPT_ROOT=$ROUX_ROOT/release/script
IMAGE_TOOL=$SCRIPT_ROOT/image.py
. "$SCRIPT_ROOT/rootfs-tree.sh"
. "$SCRIPT_ROOT/settings.sh"
. "$ROUX_ROOT/config/release/release.conf"
MUOS_PROJECT_CONF=$ROUX_ROOT/config/release
MUOS_LOCAL_CONF=$ROUX_ROOT/config/local
MUOS_SIGNING_ROOT=
[ ! -r "$MUOS_LOCAL_CONF/builder.conf" ] || . "$MUOS_LOCAL_CONF/builder.conf"
MUOS_RELEASE_KEYS=${MUOS_SIGNING_ROOT:-$MUOS_REPO_ROOT/signing}
export MUOS_VERSION MUOS_CODENAME MUOS_PROJECT_CONF MUOS_LOCAL_CONF MUOS_RELEASE_KEYS
LOAD_SETTINGS
SIZE=$(PLATFORM_SETTING ROOTFS_SIZE "$ROOTFS_PLATFORM")
MIN_FREE=$(PLATFORM_SETTING ROOTFS_MIN_FREE "$ROOTFS_PLATFORM")

INTERNAL_REPO=$MUOS_REPO_ROOT/internal
CORE_DIR=$WORKSPACE/core
CORE_DOWNLOAD_ONLY=$MUOS_PROJECT_CONF/core-download-only
LIBPACK_STORE=$INTERNAL_REPO/device/common/pack
ROOTFS_IMAGE=$ROOTFS_PLATFORM.img
DEVICE_PACKAGE=$(printf '%s' "$DEVICE_NAME" | tr '[:upper:]' '[:lower:]')
IMAGE_NAME=MustardOS_${DEVICE_NAME}_${MUOS_VERSION}_${MUOS_CODENAME}.img

[ -f "$WORKSPACE/base/$DEVICE_PACKAGE.img" ] || { echo "No base image for $DEVICE_NAME in $WORKSPACE/base" >&2; exit 1; }
[ -r "$CORE_DIR/architecture" ] || { echo "No cores in $CORE_DIR, so run ./roux cores" >&2; exit 1; }

mkdir -p "$OUTPUT_DIR"
STAGE=$(mktemp -d "$OUTPUT_DIR/.image.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
trap 'exit 1' INT TERM HUP
DEVICE_IMAGE=$STAGE/$DEVICE_PACKAGE.img
EXT4=$STAGE/rootfs.ext4
MOUNT_POINT=$STAGE/tree
OPT=$MOUNT_POINT/opt/muos

printf '\nBuilding %s\n' "$IMAGE_NAME"
cp --reflink=auto "$WORKSPACE/base/$DEVICE_PACKAGE.img" "$DEVICE_IMAGE"
cp -a --reflink=auto "$MUSTARDOS_TREE" "$MOUNT_POINT"
INSTALL_DEVICE_TREE
for DIR in boot mmc sdcard usb; do mkdir -p "$MOUNT_POINT/mnt/$DIR"; done
for REQUIRED in init sbin/init bin/sh sbin/udevd lib/ld-linux-aarch64.so.1 opt/muos/script/init/sysinit opt/muos/frontend/module/muxfrontend; do
	[ -x "$MOUNT_POINT/$REQUIRED" ] || { echo "Missing boot executable /$REQUIRED" >&2; exit 1; }
done
sh "$OPT/script/system/rootfs.sh" install "$MOUNT_POINT"
CREATE_ARCHIVE 'initial user data' init "$INTERNAL_REPO" "$OPT/share/archive/muos.init.zip"
CREATE_ARCHIVE 'RetroArch configuration' config "$OPT/share/info" "$OPT/share/archive/ra.config.zip"
CREATE_ARCHIVE 'name configuration' name "$OPT/share/info" "$OPT/share/archive/muos.name.zip"
INSTALL_CORES "$OPT"

LIBPACK_LIST=$INTERNAL_REPO/share/conf/libpack.list
if [ -f "$LIBPACK_LIST" ]; then
	printf '\t- Building compressed library pack\n'
	python3 -I "$SCRIPT_ROOT/libpack.py" "$MOUNT_POINT" "$LIBPACK_LIST" "$LIBPACK_STORE" "$(LIBPACK_NAME)"
	STAGE_PLATFORM_PACK "$OPT"
fi
case "$ROOTFS_PLATFORM" in
	h700 | a133)
		if [ -d "$OPT/share/wasabi/cedar" ]; then
			cp -f "$OPT/share/wasabi/cedar/etc/cedarx.conf" "$MOUNT_POINT/etc/cedarx.conf"
			cp -f "$OPT/share/wasabi/cedar/etc/cedarc.conf" "$MOUNT_POINT/etc/cedarc.conf"
		fi
		;;
	*) rm -rf "$OPT/share/wasabi/cedar" ;;
esac

[ ! -f "$WORKSPACE/var/build.id" ] || cp "$WORKSPACE/var/build.id" "$OPT/config/system/build"
PREPARE_KERNEL_MODULES
UPDATE_DEVICE_HEAD
python3 "$IMAGE_TOOL" resize "$DEVICE_IMAGE" "$((SIZE * 1048576))" >/dev/null
MUOS_RELEASE_KEYS=$MUOS_RELEASE_KEYS sh "$SCRIPT_ROOT/stamp.sh" "$DEVICE_IMAGE" "$MOUNT_POINT" "$DEVICE_PACKAGE"

truncate -s "${SIZE}M" "$EXT4"
FAKEROOT=$(command -v fakeroot-sysv || command -v fakeroot)
"$FAKEROOT" -- sh -eu -c '
	chown -hR 0:0 "$1"
	mknod -m 600 "$1/dev/console" c 5 1
	mknod -m 666 "$1/dev/null" c 1 3
	mke2fs -q -F -t ext4 -b 4096 -L ROOTFS -O ^64bit,^orphan_file,^metadata_csum_seed -d "$1" "$2"
' sh "$MOUNT_POINT" "$EXT4"
e2fsck -fn "$EXT4" >/dev/null
CHECK_ROOTFS_FREE "$EXT4" "$MIN_FREE"
python3 "$IMAGE_TOOL" assemble "$DEVICE_IMAGE" "$EXT4" "$WORKSPACE/user/userdata.img" "$STAGE/$IMAGE_NAME" >/dev/null
mv -f "$STAGE/$IMAGE_NAME" "$OUTPUT_DIR/$IMAGE_NAME"
printf '\t- Wrote %s/%s\n' "$OUTPUT_DIR" "$IMAGE_NAME"
