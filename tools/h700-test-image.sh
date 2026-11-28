#!/bin/sh
# Assemble a first-boot test card from a Roux package tree and the H700 BSP.
set -eu
MUSTARDOS_TREE=$1
OUTPUT_DIR=$2
WORKSPACE=$3
export MUOS_REPO_ROOT
MUOS_REPO_ROOT=$4
SCRIPT_ROOT=$ROUX_ROOT/release/script
. "$SCRIPT_ROOT/rootfs-tree.sh"
. "$SCRIPT_ROOT/settings.sh"
. "$ROUX_ROOT/config/release/release.conf"
export MUOS_VERSION MUOS_CODENAME
MUOS_PROJECT_CONF=$ROUX_ROOT/config/release
MUOS_LOCAL_CONF=$ROUX_ROOT/config/local
LOAD_SETTINGS
SIZE=$(PLATFORM_SETTING ROOTFS_SIZE h700)
MIN_FREE=$(PLATFORM_SETTING ROOTFS_MIN_FREE h700)
DEVICE_PACKAGE=rg35xx-h
IMAGE_NAME=Roux_RG35XX-H_test.img
STAGE=$(mktemp -d "$OUTPUT_DIR/.test-image.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
trap 'exit 1' INT TERM HUP
HEAD=$STAGE/$DEVICE_PACKAGE.img
EXT4=$STAGE/rootfs.ext4
MOUNT_POINT=$STAGE/tree
cp --reflink=auto "$WORKSPACE/base/$DEVICE_PACKAGE.img" "$HEAD"
cp -a --reflink=auto "$MUSTARDOS_TREE" "$MOUNT_POINT"
INSTALL_DEVICE_TREE
for DIR in boot mmc sdcard usb; do mkdir -p "$MOUNT_POINT/mnt/$DIR"; done
OPT=$MOUNT_POINT/opt/muos
for REQUIRED in init sbin/init bin/sh sbin/udevd lib/ld-linux-aarch64.so.1 opt/muos/script/init/sysinit opt/muos/frontend/module/muxfrontend; do
	[ -x "$MOUNT_POINT/$REQUIRED" ] || { echo "Missing boot executable /$REQUIRED" >&2; exit 1; }
done
sh "$OPT/script/system/rootfs.sh" install "$MOUNT_POINT"
CREATE_ARCHIVE 'initial user data' init "$MUOS_REPO_ROOT/internal" "$OPT/share/archive/muos.init.zip"
CREATE_ARCHIVE 'RetroArch configuration' config "$OPT/share/info" "$OPT/share/archive/ra.config.zip"
CREATE_ARCHIVE 'name configuration' name "$OPT/share/info" "$OPT/share/archive/muos.name.zip"
cp "$WORKSPACE/var/build.id" "$OPT/config/system/build"
PREPARE_KERNEL_MODULES
python3 "$SCRIPT_ROOT/image.py" resize "$HEAD" "$((SIZE * 1048576))"
# A test head must already contain the packaged kernel and board data.
for COMPONENT in kernel.bin sunxi.dtb boot_package.fex; do
	python3 "$SCRIPT_ROOT/component.py" "$HEAD" "$OPT/device/package/$COMPONENT" "$(stat -c %s "$HEAD")" >/dev/null || {
		echo "Device head does not contain $COMPONENT" >&2
		exit 1
	}
done
sh "$SCRIPT_ROOT/stamp.sh" "$HEAD" "$MOUNT_POINT" "$DEVICE_PACKAGE"
truncate -s "${SIZE}M" "$EXT4"
FAKEROOT=$(command -v fakeroot-sysv || command -v fakeroot)
"$FAKEROOT" -- sh -eu -c '
	chown -hR 0:0 "$1"
	mknod -m 600 "$1/dev/console" c 5 1
	mknod -m 666 "$1/dev/null" c 1 3
	mke2fs -q -F -t ext4 -b 4096 -L ROOTFS -O ^64bit,^orphan_file,^metadata_csum_seed -d "$1" "$2"
' sh "$MOUNT_POINT" "$EXT4"
e2fsck -fn "$EXT4"
CHECK_ROOTFS_FREE "$EXT4" "$MIN_FREE"
python3 "$SCRIPT_ROOT/image.py" assemble "$HEAD" "$EXT4" "$WORKSPACE/user/userdata.img" "$STAGE/$IMAGE_NAME"
mv -f "$STAGE/$IMAGE_NAME" "$OUTPUT_DIR/$IMAGE_NAME"
printf 'Test image: %s/%s\n' "$OUTPUT_DIR" "$IMAGE_NAME"
