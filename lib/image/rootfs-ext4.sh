#!/bin/sh
set -eu

# The caller supplies a private staging tree for the device nodes.
MOUNT_POINT=$1
EXT4=$2
SIZE=$3
FS_UUID=${4:-}
FS_LABEL=${5:-ROOTFS}
FS_FEATURES=${6:-}
# Copy-on-write makes mke2fs's many small writes about three times slower on btrfs.
NEW_FILE() {
	rm -f "$EXT4"
	: >"$EXT4"
	chattr +C "$EXT4" 2>/dev/null || :
	truncate -s "${SIZE}M" "$EXT4"
}
NEW_FILE
if [ -n "${ROUX_IMAGE_MARKS:-}" ] && command -v ext4fill >/dev/null 2>&1; then
	# shellcheck disable=SC2086
	if mke2fs -q -F -t ext4 -b 4096 -L "$FS_LABEL" ${FS_UUID:+-U "$FS_UUID"} -O "^64bit,^orphan_file,^metadata_csum_seed${FS_FEATURES:+,$FS_FEATURES}" "$EXT4" &&
		python3 -I "$ROUX_ROOT/lib/image/place.py" "$MOUNT_POINT" "$EXT4" "$ROUX_IMAGE_MARKS" "$ROUX_WORKSPACE/shared/areas" "$ROUX_IMAGE_ARCH" \
			"$ROUX_IMAGE_PLATFORM" "$ROUX_IMAGE_COOKBOOK" "$ROUX_IMAGE_OUT" "$ROUX_IMAGE_SYSTEM" "$ROUX_ROOT/config/backgrounds.list" $ROUX_IMAGE_PACKAGES; then
		: >"$MOUNT_POINT/dev/console"
		: >"$MOUNT_POINT/dev/null"
		e2fsck -fn "$EXT4" >/dev/null
		exit
	fi
	printf 'Warning: could not share files with other images, so this one is written in full\n' >&2
	rm -f "$ROUX_IMAGE_MARKS"
	NEW_FILE
fi
FAKEROOT=$(command -v fakeroot-sysv || command -v fakeroot)
"$FAKEROOT" -- sh -eu -c '
	chown -hR 0:0 "$1"
	mknod -m 600 "$1/dev/console" c 5 1
	mknod -m 666 "$1/dev/null" c 1 3
	mke2fs -q -F -t ext4 -b 4096 -L "$3" ${4:+-U "$4"} -O ^64bit,^orphan_file,^metadata_csum_seed${5:+,$5} -E no_copy_xattrs -d "$1" "$2"
' sh "$MOUNT_POINT" "$EXT4" "$FS_LABEL" "$FS_UUID" "$FS_FEATURES"
e2fsck -fn "$EXT4" >/dev/null
