#!/bin/sh
set -eu

. "$(dirname "$0")/../core/temp.sh"
ROUX_USE_TEMP "$(CDPATH='' cd "$(dirname "$0")/../.." && pwd)" || exit 1

SCRIPT_DIR=$(dirname "$0")
SCRIPT_DIR=$(CDPATH='' cd "$SCRIPT_DIR" && pwd)
REPO_ROOT=${MUOS_REPO_ROOT:?MUOS_REPO_ROOT is required}
MUOS_VERSION=${MUOS_VERSION:?MUOS_VERSION is required}
MUOS_CODENAME=${MUOS_CODENAME:?MUOS_CODENAME is required}
IMAGE=${1:?disk image required}
ROOTFS=${2:?mounted rootfs required}
DEVICE=${3:?device package name required}
PACKAGE=${DEVICE_PACKAGE_DIR:-${ROUX_ROOT:-$SCRIPT_DIR/../..}/device/$DEVICE/files/package}
MANIFEST_DIR=$ROOTFS/opt/muos/share/info/integrity
MANIFEST=$MANIFEST_DIR/manifest
RELEASE_METADATA=$MANIFEST_DIR/release.txt
TREE_TOOL=$SCRIPT_DIR/tree-digest.sh
TREE_CACHE=${MUOS_TREE_CACHE:-}

[ -d "$PACKAGE" ] || { printf 'Error: device package not found: %s\n' "$PACKAGE" >&2; exit 1; }
[ -d "$ROOTFS/opt/muos" ] || { printf 'Error: MustardOS rootfs not mounted at: %s\n' "$ROOTFS" >&2; exit 1; }

if ! (
	cd "$PACKAGE"
	sha256sum -c SHA256SUMS >/dev/null
); then
	printf 'Error: package checksum verification failed: %s\n' "$DEVICE" >&2
	exit 1
fi

ROOT_OFFSET=$(python3 "$SCRIPT_DIR/image.py" locate "$IMAGE" rootfs 2>/dev/null) || ROOT_OFFSET=
ROOT_OFFSET=${ROOT_OFFSET%% *}
case "$ROOT_OFFSET" in
	''|*[!0-9]*) printf 'Error: unable to find rootfs offset in %s\n' "$IMAGE" >&2; exit 1 ;;
esac

mkdir -p "$MANIFEST_DIR"
BUILD_ID=$(tr -d '\r\n' <"$ROOTFS/opt/muos/config/system/build" 2>/dev/null || printf unknown)
IMAGE_SOURCE_NAME=$(basename "$IMAGE")
IMAGE_STEM=MustardOS_$(printf '%s' "${IMAGE_SOURCE_NAME%.img}" | tr '[:lower:]' '[:upper:]')
IMAGE_NAME=${IMAGE_STEM}_${MUOS_VERSION}_${MUOS_CODENAME}.img
STAMP_TIME=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
ROOT_DEVICE=$(tr -d '\r\n' <"$ROOTFS/opt/muos/device/config/storage/root/dev")
case "$ROOT_DEVICE" in
	''|*[!A-Za-z0-9]*) printf 'Error: invalid root device name: %s\n' "$ROOT_DEVICE" >&2; exit 1 ;;
esac
BOOT_DEVICE=/dev/$ROOT_DEVICE

cat >"$RELEASE_METADATA" <<EOF
Release: $MUOS_VERSION $MUOS_CODENAME
Build: $BUILD_ID
Device: $DEVICE
Image: $IMAGE_NAME
Manifest format: 1
Stamped: $STAMP_TIME
EOF

cat >"$MANIFEST" <<EOF
meta|format|1
meta|release|$MUOS_VERSION $MUOS_CODENAME
meta|build|$BUILD_ID
meta|device|$DEVICE
meta|image|$IMAGE_NAME
meta|boot_device|$BOOT_DEVICE
EOF

APPEND_TREE() {
	CATEGORY=$1
	RUNTIME_PATH=$2
	HOST_PATH=$3
	DIGEST=
	if [ "$CATEGORY" != device ] && [ -n "$TREE_CACHE" ] && [ -r "$TREE_CACHE" ]; then
		DIGEST=$(awk -F'|' -v CATEGORY="$CATEGORY" '$1 == CATEGORY { print $2; exit }' "$TREE_CACHE")
	fi
	if [ -z "$DIGEST" ]; then
		DIGEST=$(sh "$TREE_TOOL" "$HOST_PATH")
		if [ "$CATEGORY" != device ] && [ -n "$TREE_CACHE" ]; then
			printf '%s|%s\n' "$CATEGORY" "$DIGEST" >>"$TREE_CACHE"
		fi
	fi
	printf 'tree|%s|%s|%s\n' "$CATEGORY" "$RUNTIME_PATH" "$DIGEST" >>"$MANIFEST"
}

APPEND_RAW() {
	CATEGORY=$1
	OFFSET=$2
	LENGTH=$3
	START_SECTOR=$((OFFSET / 512))
	END_SECTOR=$(((OFFSET + LENGTH + 511) / 512))
	SECTOR_COUNT=$((END_SECTOR - START_SECTOR))
	DIGEST=$(dd if="$IMAGE" bs=1M iflag=skip_bytes,count_bytes skip=$((START_SECTOR * 512)) \
		count=$((SECTOR_COUNT * 512)) 2>/dev/null | sha256sum)
	DIGEST=${DIGEST%% *}
	RECORD=$(printf 'raw|%s|%s|%s|%s' "$CATEGORY" "$START_SECTOR" "$SECTOR_COUNT" "$DIGEST")
	grep -F -x "$RECORD" "$MANIFEST" >/dev/null 2>&1 || printf '%s\n' "$RECORD" >>"$MANIFEST"
}

APPEND_COMPONENTS() {
	CATEGORY=$1
	shift
	FOUND=0
	for PATTERN in "$@"; do
		for COMPONENT in $(find "$PACKAGE" -type f -name "$PATTERN" -print | LC_ALL=C sort); do
			if OFFSET=$(python3 "$SCRIPT_DIR/component.py" "$IMAGE" "$COMPONENT" "$ROOT_OFFSET"); then
				LENGTH=$(stat -c '%s' "$COMPONENT")
				APPEND_RAW "$CATEGORY" "$OFFSET" "$LENGTH"
				FOUND=1
			fi
		done
	done
	[ "$FOUND" -eq 1 ]
}

APPEND_TREE scripts /opt/muos/script "$ROOTFS/opt/muos/script"
APPEND_TREE frontend /opt/muos/frontend "$ROOTFS/opt/muos/frontend"
APPEND_TREE device /opt/muos/device "$ROOTFS/opt/muos/device"
if [ -d "$ROOTFS/lib/modules" ]; then
	APPEND_TREE modules /lib/modules "$ROOTFS/lib/modules"
else
	printf 'none|modules|No kernel modules in this image\n' >>"$MANIFEST"
fi
printf 'file|provenance|/opt/muos/share/info/integrity/release.txt|%s\n' \
	"$(sha256sum "$RELEASE_METADATA" | cut -d' ' -f1)" >>"$MANIFEST"

. "$SCRIPT_DIR/device.sh"
DEVICE_LOAD "$DEVICE"

APPEND_REGIONS() {
	REGION_CATEGORY=$1
	shift
	while [ "$#" -ge 2 ]; do
		APPEND_RAW "$REGION_CATEGORY" "$1" "$2"
		shift 2
	done
}

if ! APPEND_COMPONENTS kernel kernel.bin Image uImage; then
	if [ -n "$DEVICE_STAMP_KERNEL" ]; then
		APPEND_REGIONS kernel $DEVICE_STAMP_KERNEL
	else
		printf 'none|kernel|No separately measurable kernel component\n' >>"$MANIFEST"
	fi
fi

if ! APPEND_COMPONENTS dtb '*.dtb'; then
	if [ -n "$DEVICE_STAMP_DTB" ]; then
		APPEND_REGIONS dtb $DEVICE_STAMP_DTB
	else
		printf 'none|dtb|No separately measurable device tree\n' >>"$MANIFEST"
	fi
fi

if ! APPEND_COMPONENTS ramdisk ramdisk.img; then
	if [ -n "$DEVICE_STAMP_RAMDISK" ]; then
		APPEND_REGIONS ramdisk $DEVICE_STAMP_RAMDISK
	else
		printf 'none|ramdisk|No separate initial ramdisk in this image format\n' >>"$MANIFEST"
	fi
fi

APPEND_COMPONENTS bootloader u-boot.fex monitor.fex scp.fex uboot.img || APPEND_REGIONS bootloader $DEVICE_STAMP_BOOTLOADER

if APPEND_COMPONENTS boot_resources boot_package.fex boot.ini extlinux.conf; then
	BOOT_RESOURCES_FOUND=1
else
	BOOT_RESOURCES_FOUND=0
fi
if [ -n "$DEVICE_STAMP_BOOT_RESOURCES" ]; then
	APPEND_REGIONS boot_resources $DEVICE_STAMP_BOOT_RESOURCES
	BOOT_RESOURCES_FOUND=1
fi
[ "$BOOT_RESOURCES_FOUND" -eq 1 ] || \
	printf 'none|boot_resources|No separately measurable boot resources\n' >>"$MANIFEST"

chmod 0644 "$MANIFEST" "$RELEASE_METADATA"

printf '%s\t%s\n' "$DEVICE" "$IMAGE_NAME"
