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
	[ -d "$ROUX_WORKSPACE/base" ] || ROUX_DIE "No workspace at $ROUX_WORKSPACE, run ./roux workspace-init FOLDER first"
	[ -n "$ROUX_REPO_ROOT" ] || ROUX_DIE "Set ROUX_REPO_ROOT in config/local.conf"
	mkdir -p "$ROUX_WORKSPACE/var"
	ROUX_SYNC_IMAGES
	ROUX_LOG "Fetching the latest signed cores"
	"$ROUX_ROOT/roux" -a "$ROUX_ARCH" cores || ROUX_DIE "The cores could not be fetched"
}

ROUX_IMAGE() {
	ROUX_CHECK_DEVICES "$@"
	ROUX_IM_DEVICES=$(ROUX_DEVICE_TARGETS "$@" | tr '\n' ' ')
	ROUX_IMAGE_SETUP
	ROUX_IM_PLATFORMS=$(for ROUX_IM_D in $ROUX_IM_DEVICES; do ROUX_DEVICE_FIELD "$ROUX_IM_D" 1 | tr '[:upper:]' '[:lower:]'; done | sort -u)
	for ROUX_IM_P in $ROUX_IM_PLATFORMS; do
		ROUX_LOG "Building the $ROUX_IM_P rootfs, frontend and emulators"
		"$ROUX_ROOT/roux" -a "$ROUX_ARCH" -p "$ROUX_IM_P" rootfs mustardos || ROUX_DIE "The $ROUX_IM_P rootfs did not build"
	done
	for ROUX_IM_D in $ROUX_IM_DEVICES; do
		ROUX_IM_P=$(ROUX_DEVICE_FIELD "$ROUX_IM_D" 1 | tr '[:upper:]' '[:lower:]')
		sh "$ROUX_ROOT/tools/device-image.sh" "$ROUX_OUT/platform/$ROUX_IM_P/rootfs/mustardos" \
			"$ROUX_WORKSPACE/device" "$ROUX_WORKSPACE" "$ROUX_REPO_ROOT" "$ROUX_IM_D" "$ROUX_IM_P" ||
			ROUX_DIE "The $ROUX_IM_D image did not build"
	done
	ROUX_LOG "Images are in $ROUX_WORKSPACE/device"
}

ROUX_RELEASE_IMAGES() {
	ROUX_CHECK_DEVICES "$@"
	ROUX_RI_DEVICES=$(ROUX_DEVICE_TARGETS "$@" | tr '\n' ' ')
	ROUX_LOG "Building, verifying and compressing: $ROUX_RI_DEVICES"
	# shellcheck disable=SC2086
	ROUX_IMAGE $ROUX_RI_DEVICES
	# shellcheck disable=SC2086
	ROUX_VERIFY $ROUX_RI_DEVICES
	# shellcheck disable=SC2086
	ROUX_COMPRESS $ROUX_RI_DEVICES
	ROUX_LOG "Release files for $ROUX_RI_DEVICES are in $ROUX_WORKSPACE/compress and $ROUX_WORKSPACE/torrent"
}

ROUX_VERIFY() {
	ROUX_CHECK_DEVICES "$@"
	. "$ROUX_ROOT/config/release/release.conf"
	set -- $(ROUX_DEVICE_TARGETS "$@")
	ROUX_VF_KEYS=$(sed -n "s/^MUOS_SIGNING_ROOT='\(.*\)'$/\1/p" "$ROUX_ROOT/config/local/builder.conf" 2>/dev/null)
	for ROUX_VF_D in "$@"; do
		ROUX_VF_IMAGE=$ROUX_WORKSPACE/device/MustardOS_${ROUX_VF_D}_${MUOS_VERSION}_${MUOS_CODENAME}.img
		[ -f "$ROUX_VF_IMAGE" ] || ROUX_DIE "No image for $ROUX_VF_D, so run ./roux image $ROUX_VF_D"
		MUOS_REPO_ROOT=$ROUX_REPO_ROOT MUOS_RELEASE_KEYS=${ROUX_VF_KEYS:-$ROUX_REPO_ROOT/signing} \
			sh "$ROUX_ROOT/release/script/verify.sh" "$ROUX_VF_IMAGE" "$(ROUX_DEVICE_FIELD "$ROUX_VF_D" 3)" ||
			ROUX_DIE "$ROUX_VF_D did not verify"
	done
}

ROUX_COMPRESS() {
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
