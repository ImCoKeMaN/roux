#!/bin/sh
set -eu

# shellcheck disable=SC2034

SCRIPT_ROOT=$(CDPATH='' cd "$(dirname "$0")" && pwd)
# shellcheck disable=SC2034
BUILDER_ROOT=$(CDPATH='' cd "$SCRIPT_ROOT/.." && pwd)

# shellcheck source=/dev/null
. "$SCRIPT_ROOT/config.sh"
# shellcheck source=/dev/null
. "$SCRIPT_ROOT/action.sh"
. "$SCRIPT_ROOT/progress.sh"
. "$SCRIPT_ROOT/memory.sh"

if [ "$#" -gt 0 ]; then
	ROOTFS_DEVICES=$*
	for ROOTFS_DEVICE in "$@"; do
		DEVICE_DETAILS "$ROOTFS_DEVICE" >/dev/null
	done
else
	ROOTFS_DEVICES=$(DEVICE_LIST | tr '|' ' ')
fi

DEVICE_SELECTED() {
	DEVICE_WANTED=$1
	for DEVICE_CANDIDATE in $ROOTFS_DEVICES; do
		[ "$DEVICE_CANDIDATE" = "$DEVICE_WANTED" ] && return 0
	done
	return 1
}

ROOTFS_PLATFORMS=$(PLATFORM_LIST | tr '|' ' ')
ROOTFS_TOTAL=0
for ROOTFS_PLATFORM in $ROOTFS_PLATFORMS; do
	ROOTFS_TOTAL=$((ROOTFS_TOTAL + 1))
done
ROOTFS_CURRENT=0
PREPARE_MEMORY
ROOTFS_REUSE_PREPARED=${ROOTFS_REUSE_PREPARED:-0}
case "$ROOTFS_REUSE_PREPARED" in 0|1) ;; *) printf 'Error: invalid rootfs reuse mode\n' >&2; exit 1 ;; esac
if [ "$ROOTFS_REUSE_PREPARED" -eq 1 ]; then
	printf '\nReusing every prepared platform rootfs\n'
	for ROOTFS_PLATFORM in $ROOTFS_PLATFORMS; do
		PLATFORM_DETAILS "$ROOTFS_PLATFORM"
		printf '\t- %s\n' "$PLATFORM_ROOTFS"
	done
else
	printf '\nRefreshing every platform rootfs\n'
	for ROOTFS_PLATFORM in $ROOTFS_PLATFORMS; do
		PLATFORM_DETAILS "$ROOTFS_PLATFORM"
		printf '\nPreparing %s rootfs\n' "$ROOTFS_PLATFORM"
		ROOTFS_PREPARE_ONLY=1 "$SH_COMMAND" "$SCRIPT_ROOT/rootfs.sh" "$PLATFORM_ROOTFS" "$PLATFORM_PARTITION"
		ROOTFS_CURRENT=$((ROOTFS_CURRENT + 1))
		PRINT_PROGRESS "$ROOTFS_CURRENT" "$ROOTFS_TOTAL" "$ROOTFS_PLATFORM rootfs complete"
	done
fi

printf '\nSpecialising selected device images\n'
for ROOTFS_PLATFORM in $ROOTFS_PLATFORMS; do
	PLATFORM_DETAILS "$ROOTFS_PLATFORM"
	IMAGE_OLD_IFS=$IFS
	IFS='
'
	set -f
	# shellcheck disable=SC2086
	set -- $PLATFORM_IMAGES
	set +f
	IFS=$IMAGE_OLD_IFS
	SELECTED_IMAGES=
	for ROOTFS_IMAGE in "$@"; do
		ROOTFS_IMAGE_NAME=${ROOTFS_IMAGE##*/}
		ROOTFS_DEVICE=${ROOTFS_IMAGE_NAME#MustardOS_}
		ROOTFS_DEVICE=${ROOTFS_DEVICE%%_*}
		DEVICE_SELECTED "$ROOTFS_DEVICE" || continue
		SELECTED_IMAGES="${SELECTED_IMAGES}${SELECTED_IMAGES:+
}$ROOTFS_IMAGE"
	done
	[ -n "$SELECTED_IMAGES" ] || continue
	IMAGE_OLD_IFS=$IFS
	IFS='
'
	set -f
	# shellcheck disable=SC2086
	set -- $SELECTED_IMAGES
	set +f
	IFS=$IMAGE_OLD_IFS
	printf '\nBuilding %s release images\n' "$ROOTFS_PLATFORM"
	ROOTFS_SKIP_PREPARE=1 "$SH_COMMAND" "$SCRIPT_ROOT/rootfs.sh" "$PLATFORM_ROOTFS" "$PLATFORM_PARTITION" "$@"
done
