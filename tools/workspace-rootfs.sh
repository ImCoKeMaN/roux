#!/bin/sh
set -eu

platform=$1
image=$2
exec 9>"$image.lock"
flock -x 9
[ ! -f "$image" ] || exit 0
. "$ROUX_ROOT/release/script/settings.sh"
LOAD_SETTINGS
size=$(PLATFORM_SETTING ROOTFS_SIZE "$platform")
"$ROUX_ROOT/roux" -p "$platform" rootfs mustardos

stage=$(mktemp -d "$(dirname "$image")/.rootfs.XXXXXX")
trap 'rm -rf "$stage"' EXIT
cp -a --reflink=auto "$MUOS_ROUX_OUT/platform/$platform/rootfs/mustardos" "$stage/tree"
sh "$ROUX_ROOT/tools/rootfs-ext4.sh" "$stage/tree" "$stage/rootfs.img" "$size"
mv "$stage/rootfs.img" "$image"
