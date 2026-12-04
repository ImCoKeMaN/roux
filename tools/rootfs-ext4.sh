#!/bin/sh
set -eu

# The caller supplies a private staging tree for the device nodes.
MOUNT_POINT=$1
EXT4=$2
SIZE=$3
FS_UUID=${4:-}
FS_LABEL=${5:-ROOTFS}
# Copy-on-write makes mke2fs's many small writes about three times slower on btrfs.
rm -f "$EXT4"
: >"$EXT4"
chattr +C "$EXT4" 2>/dev/null || :
truncate -s "${SIZE}M" "$EXT4"
FAKEROOT=$(command -v fakeroot-sysv || command -v fakeroot)
"$FAKEROOT" -- sh -eu -c '
	chown -hR 0:0 "$1"
	mknod -m 600 "$1/dev/console" c 5 1
	mknod -m 666 "$1/dev/null" c 1 3
	mke2fs -q -F -t ext4 -b 4096 -L "$3" ${4:+-U "$4"} -O ^64bit,^orphan_file,^metadata_csum_seed -E no_copy_xattrs -d "$1" "$2"
' sh "$MOUNT_POINT" "$EXT4" "$FS_LABEL" "$FS_UUID"
e2fsck -fn "$EXT4" >/dev/null
