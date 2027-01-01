#!/bin/sh
set -eu

LAYER=$1
ROOTFS_PLATFORM=$2
SCRIPT_ROOT=$ROUX_ROOT/lib/release
. "$SCRIPT_ROOT/rootfs-tree.sh"
INTERNAL_REPO=$MUOS_REPO_ROOT/internal
ROOTFS_IMAGE=$ROOTFS_PLATFORM.img
MOUNT_POINT=$LAYER/tree
LIBPACK_STORE=$LAYER/pack
mkdir -p "$LIBPACK_STORE"

PREPARE_SYSTEM "$LAYER/init-source"
rm -rf "$LAYER/init-source"
PREPARE_KERNEL_MODULES
for TREE in scripts:opt/muos/script frontend:opt/muos/frontend modules:lib/modules; do
	[ ! -d "$MOUNT_POINT/${TREE#*:}" ] || printf '%s|%s\n' "${TREE%%:*}" "$(sh "$SCRIPT_ROOT/tree-digest.sh" "$MOUNT_POINT/${TREE#*:}")"
done >"$LAYER/digests"
