#!/bin/sh

ROUX_IMAGE_MAP=$ROUX_ROOT/config/release/image.conf

ROUX_DEVICE_ROWS() {
	sed -e 's/#.*//' "$ROUX_IMAGE_MAP" | awk -F '|' 'NF >= 3 && $1 != "" { print $1 "|" $2 "|" $3 }'
}

ROUX_DEVICE_LIST() {
	printf '%-8s %-16s %s\n' PLATFORM DEVICE PARTITION
	ROUX_DEVICE_ROWS | awk -F '|' '{ printf "%-8s %-16s %s\n", tolower($1), $2, $3 }'
}

ROUX_DEVICE_FIELD() {
	ROUX_DEVICE_ROWS | awk -F '|' -v device="$1" -v field="$2" 'toupper($2) == toupper(device) { print $field; exit }'
}

ROUX_IS_DEVICE_LIST() {
	[ "$#" -gt 0 ] || return 1
	[ "$#" -eq 1 ] && [ "$1" = all ] && return 0
	for ROUX_ID in "$@"; do
		[ -n "$(ROUX_DEVICE_FIELD "$ROUX_ID" 2)" ] || return 1
	done
}

ROUX_CHECK_DEVICES() {
	[ "$#" -gt 0 ] || ROUX_DIE "Name the devices, or all (see ./roux devices)"
	[ "$#" -eq 1 ] && [ "$1" = all ] && return 0
	for ROUX_CD in "$@"; do
		[ -n "$(ROUX_DEVICE_FIELD "$ROUX_CD" 2)" ] || ROUX_DIE "No device named $ROUX_CD in config/release/image.conf (see ./roux devices)"
	done
}

ROUX_DEVICE_TARGETS() {
	[ "$#" -gt 0 ] || ROUX_DIE "Name the devices, or all (see ./roux devices)"
	if [ "$#" -eq 1 ] && [ "$1" = all ]; then
		ROUX_DEVICE_ROWS | cut -d '|' -f 2
		return
	fi
	for ROUX_DT in "$@"; do
		ROUX_DT_NAME=$(ROUX_DEVICE_FIELD "$ROUX_DT" 2)
		[ -n "$ROUX_DT_NAME" ] || ROUX_DIE "No device named $ROUX_DT in config/release/image.conf (see ./roux devices)"
		printf '%s\n' "$ROUX_DT_NAME"
	done
}

ROUX_IMAGE_SETUP() {
	[ -n "$ROUX_REPO_ROOT" ] || ROUX_DIE "Set ROUX_REPO_ROOT in config/local.conf"
	ROUX_PREPARE_WORKSPACE
}

ROUX_IMAGE_OPTIONS() {
	ROUX_IO_KERNEL=$ROUX_IMAGE_KERNEL
	ROUX_IO_COOKBOOK=$ROUX_IMAGE_COOKBOOK
	ROUX_IO_REST=
	while [ "$#" -gt 0 ]; do
		case "$1" in
			--cookbook)
				[ "$#" -ge 2 ] || ROUX_DIE "--cookbook needs a name, from ./roux cookbook list"
				ROUX_IO_COOKBOOK=$2
				shift 2
				;;
			--kernel)
				[ "$#" -ge 2 ] || ROUX_DIE "--kernel needs stock or roux"
				ROUX_IO_KERNEL=$2
				shift 2
				;;
			*)
				ROUX_IO_REST="$ROUX_IO_REST $1"
				shift
				;;
		esac
	done
	case "$ROUX_IO_KERNEL" in stock | roux) ;; *) ROUX_DIE "--kernel is stock or roux, not $ROUX_IO_KERNEL" ;; esac
	[ "$ROUX_IO_COOKBOOK" = mustardos ] || [ -r "$ROUX_ROOT/cookbooks/$ROUX_IO_COOKBOOK.list" ] ||
		ROUX_DIE "No cookbook named $ROUX_IO_COOKBOOK; ./roux cookbook list shows them"
}

ROUX_IMAGE() {
	ROUX_IMAGE_OPTIONS "$@"
	set -- $ROUX_IO_REST
	ROUX_CHECK_DEVICES "$@"
	ROUX_IM_DEVICES=$(ROUX_DEVICE_TARGETS "$@" | tr '\n' ' ')
	ROUX_IMAGE_SETUP
	ROUX_IM_PLATFORMS=$(for ROUX_IM_D in $ROUX_IM_DEVICES; do ROUX_DEVICE_FIELD "$ROUX_IM_D" 1 | tr '[:upper:]' '[:lower:]'; done | sort -u)
	for ROUX_IM_P in $ROUX_IM_PLATFORMS; do
		ROUX_LOG "Building the $ROUX_IM_P rootfs from the $ROUX_IO_COOKBOOK cookbook"
		"$ROUX_ROOT/roux" -a "$ROUX_ARCH" -p "$ROUX_IM_P" rootfs "$ROUX_IO_COOKBOOK" || ROUX_DIE "The $ROUX_IM_P rootfs did not build"
	done
	for ROUX_IM_D in $ROUX_IM_DEVICES; do
		ROUX_IM_P=$(ROUX_DEVICE_FIELD "$ROUX_IM_D" 1 | tr '[:upper:]' '[:lower:]')
		ROUX_IM_LOWER=$(printf '%s' "$ROUX_IM_D" | tr '[:upper:]' '[:lower:]')
		ROUX_IMAGE_KERNEL_DIR=
		if [ "$ROUX_IO_KERNEL" = roux ]; then
			if [ "$(ROUX_BOOT_FIELD "$ROUX_IM_LOWER" kind 2>/dev/null)" = rockchip ]; then
				ROUX_BOOT_BUILD "$ROUX_IM_LOWER"
				ROUX_IMAGE_KERNEL_DIR=$ROUX_WORKSPACE/boot/$ROUX_IM_LOWER
			else
				ROUX_LOG "$ROUX_IM_D keeps its vendor kernel; Roux builds kernels from source only for devices whose boot/ sources say rockchip"
			fi
		fi
		export ROUX_IMAGE_KERNEL_DIR
		sh "$ROUX_ROOT/tools/device-image.sh" "$ROUX_OUT/platform/$ROUX_IM_P/rootfs/$ROUX_IO_COOKBOOK" \
			"$ROUX_WORKSPACE/device" "$ROUX_WORKSPACE" "$ROUX_REPO_ROOT" "$ROUX_IM_D" "$ROUX_IM_P" ||
			ROUX_DIE "The $ROUX_IM_D image did not build"
	done
	ROUX_LOG "Images are in $ROUX_WORKSPACE/device"
}

ROUX_RELEASE_IMAGES() {
	ROUX_IMAGE_OPTIONS "$@"
	ROUX_RI_KERNEL=$ROUX_IO_KERNEL
	ROUX_RI_COOKBOOK=$ROUX_IO_COOKBOOK
	set -- $ROUX_IO_REST
	ROUX_CHECK_DEVICES "$@"
	ROUX_RI_DEVICES=$(ROUX_DEVICE_TARGETS "$@" | tr '\n' ' ')
	if [ "${ROUX_UPSTREAM:-0}" = 1 ]; then
		python3 -I "$ROUX_ROOT/lib/recipes.py" refresh-cores "$ROUX_RECIPE_CACHE" "$ROUX_OUT_ROOT/updates.json" "$ROUX_SOURCES" ||
			ROUX_DIE "Could not refresh the libretro recipes"
	else
		ROUX_LOG "Upstream access is disabled; building with pinned libretro sources"
	fi
	ROUX_LOG "Building, verifying and shrinking: $ROUX_RI_DEVICES"
	# shellcheck disable=SC2086
	ROUX_IMAGE --kernel "$ROUX_RI_KERNEL" --cookbook "$ROUX_RI_COOKBOOK" $ROUX_RI_DEVICES
	# shellcheck disable=SC2086
	ROUX_VERIFY $ROUX_RI_DEVICES
	# shellcheck disable=SC2086
	ROUX_SHRINK $ROUX_RI_DEVICES
	ROUX_LOG "Release files for $ROUX_RI_DEVICES are in $ROUX_WORKSPACE/compress and $ROUX_WORKSPACE/torrent"
}

ROUX_VERIFY() {
	ROUX_CHECK_DEVICES "$@"
	. "$ROUX_ROOT/config/release/release.conf"
	set -- $(ROUX_DEVICE_TARGETS "$@")
	for ROUX_VF_D in "$@"; do
		ROUX_VF_IMAGE=$ROUX_WORKSPACE/device/MustardOS_${ROUX_VF_D}_${MUOS_VERSION}_${MUOS_CODENAME}.img
		[ -f "$ROUX_VF_IMAGE" ] || ROUX_DIE "No image for $ROUX_VF_D, so run ./roux image $ROUX_VF_D"
		MUOS_REPO_ROOT=$ROUX_REPO_ROOT \
			sh "$ROUX_ROOT/release/script/verify.sh" "$ROUX_VF_IMAGE" "$(ROUX_DEVICE_FIELD "$ROUX_VF_D" 3)" ||
			ROUX_DIE "$ROUX_VF_D did not verify"
	done
}

ROUX_SHRINK() {
	ROUX_CHECK_DEVICES "$@"
	set -- $(ROUX_DEVICE_TARGETS "$@")
	(
		ROUX_CP_LEVEL=${COMPRESS_LEVEL:-}
		. "$ROUX_ROOT/config/release/release.conf"
		[ ! -r "$ROUX_ROOT/config/settings.conf" ] || . "$ROUX_ROOT/config/settings.conf"
		[ ! -r "$ROUX_ROOT/config/local/builder.conf" ] || . "$ROUX_ROOT/config/local/builder.conf"
		[ ! -r "$ROUX_ROOT/config/local/settings.conf" ] || . "$ROUX_ROOT/config/local/settings.conf"
		[ -z "$ROUX_CP_LEVEL" ] || COMPRESS_LEVEL=$ROUX_CP_LEVEL
		ROUX_CP_IMAGES=
		for ROUX_CP_D in "$@"; do
			ROUX_CP_IMAGE=$ROUX_WORKSPACE/device/MustardOS_${ROUX_CP_D}_${MUOS_VERSION}_${MUOS_CODENAME}.img
			[ -f "$ROUX_CP_IMAGE" ] || ROUX_DIE "No image for $ROUX_CP_D, so run ./roux image $ROUX_CP_D"
			ROUX_CP_IMAGES="$ROUX_CP_IMAGES $ROUX_CP_IMAGE"
		done
		mkdir -p "$ROUX_WORKSPACE/compress" "$ROUX_WORKSPACE/torrent"
		# shellcheck disable=SC2086
		MUOS_VERSION=$MUOS_VERSION MUOS_CODENAME=$MUOS_CODENAME COMPRESS_LEVEL=${COMPRESS_LEVEL:-6} COMPRESS_JOBS=$ROUX_JOBS \
			RELEASE_ASSET_LIMIT=${RELEASE_ASSET_LIMIT:-2147483648} TORRENT_DIR=$ROUX_WORKSPACE/torrent \
			TRACKER_FILE=$ROUX_ROOT/config/release/tracker.txt \
			sh "$ROUX_ROOT/release/script/compress.sh" "$ROUX_WORKSPACE/compress" "$ROUX_WORKSPACE/var/build.id" $ROUX_CP_IMAGES
	) || ROUX_DIE "Compression failed"
}
