#!/bin/sh

PLATFORM_DETAILS() {
	PLATFORM_REQUEST=$1
	PLATFORM_MAP=$PROJECT_CONF_ROOT/image.conf
	PLATFORM_NAME=
	PLATFORM_ROOTFS=
	PLATFORM_PARTITION=
	PLATFORM_IMAGES=
	[ -r "$PLATFORM_MAP" ] || {
		printf "Error: image mapping not found: %s\n" "$PLATFORM_MAP" >&2
		return 1
	}
	while IFS='|' read -r MAP_NAME MAP_DEVICE MAP_PARTITION; do
		case "$MAP_NAME" in ''|'#'*) continue ;; esac
		case "$MAP_NAME" in *[!A-Z0-9_]*) printf "Error: invalid platform name in image mapping: %s\n" "$MAP_NAME" >&2; return 1 ;; esac
		[ "$PLATFORM_REQUEST" = ALL ] || [ "$MAP_NAME" = "$PLATFORM_REQUEST" ] || continue
		case "$MAP_DEVICE" in ''|*[!A-Za-z0-9._-]*) printf "Error: invalid device name in image mapping: %s\n" "$MAP_DEVICE" >&2; return 1 ;; esac
		case "$MAP_PARTITION" in ''|*[!0-9]*) printf "Error: invalid partition in image mapping: %s\n" "$MAP_NAME" >&2; return 1 ;; esac
		MAP_ROOTFS_PATH=$RELEASE_ROOT/rootfs/$(printf '%s' "$MAP_NAME" | tr '[:upper:]' '[:lower:]').img
		MAP_IMAGE_PATH=$RELEASE_ROOT/device/MustardOS_${MAP_DEVICE}_${MUOS_VERSION}_${MUOS_CODENAME}.img
		MAP_BASE_PATH=$RELEASE_ROOT/base/$(printf '%s' "$MAP_DEVICE" | tr '[:upper:]' '[:lower:]').img
		[ -f "$MAP_BASE_PATH" ] || { printf "Error: base image not found: %s\n" "$MAP_BASE_PATH" >&2; return 1; }
		if [ "$PLATFORM_REQUEST" != ALL ]; then
			if [ -n "$PLATFORM_ROOTFS" ] && { [ "$PLATFORM_ROOTFS" != "$MAP_ROOTFS_PATH" ] || [ "$PLATFORM_PARTITION" != "$MAP_PARTITION" ]; }; then
				printf "Error: inconsistent mapping for platform: %s\n" "$MAP_NAME" >&2
				return 1
			fi
			PLATFORM_ROOTFS=$MAP_ROOTFS_PATH
			PLATFORM_PARTITION=$MAP_PARTITION
		fi
		PLATFORM_NAME=$MAP_NAME
		PLATFORM_IMAGES="${PLATFORM_IMAGES}${PLATFORM_IMAGES:+
}$MAP_IMAGE_PATH"
	done <"$PLATFORM_MAP"
	[ -n "$PLATFORM_NAME" ] || {
		printf "Error: unknown release platform: %s\n" "$PLATFORM_REQUEST" >&2
		return 1
	}
}

PLATFORM_LIST() {
	awk -F'|' '$1 !~ /^#/ && $1 != "" && !SEEN[$1]++ { if (LIST == "") LIST = $1; else LIST = LIST "|" $1 } END { print LIST }' "$PROJECT_CONF_ROOT/image.conf"
}

DEVICE_LIST() {
	awk -F'|' '$1 !~ /^#/ && $1 != "" && $2 != "" && !SEEN[$2]++ { if (LIST == "") LIST = $2; else LIST = LIST "|" $2 } END { print LIST }' "$PROJECT_CONF_ROOT/image.conf"
}

DEVICE_DETAILS() {
	DEVICE_REQUEST=$1
	DEVICE_MAP=$PROJECT_CONF_ROOT/image.conf
	DEVICE_NAME=
	DEVICE_PLATFORM=
	DEVICE_ROOTFS=
	DEVICE_PARTITION=
	DEVICE_IMAGE=
	[ -r "$DEVICE_MAP" ] || {
		printf "Error: image mapping not found: %s\n" "$DEVICE_MAP" >&2
		return 1
	}
	DEVICE_WANTED=$(printf '%s' "$DEVICE_REQUEST" | tr '[:lower:]' '[:upper:]')
	while IFS='|' read -r MAP_NAME MAP_DEVICE MAP_PARTITION; do
		case "$MAP_NAME" in ''|'#'*) continue ;; esac
		case "$MAP_NAME" in *[!A-Z0-9_]*) printf "Error: invalid platform name in image mapping: %s\n" "$MAP_NAME" >&2; return 1 ;; esac
		case "$MAP_DEVICE" in ''|*[!A-Za-z0-9._-]*) printf "Error: invalid device name in image mapping: %s\n" "$MAP_DEVICE" >&2; return 1 ;; esac
		case "$MAP_PARTITION" in ''|*[!0-9]*) printf "Error: invalid partition in image mapping: %s\n" "$MAP_NAME" >&2; return 1 ;; esac
		[ "$(printf '%s' "$MAP_DEVICE" | tr '[:lower:]' '[:upper:]')" = "$DEVICE_WANTED" ] || continue
		DEVICE_NAME=$MAP_DEVICE
		DEVICE_PLATFORM=$MAP_NAME
		DEVICE_ROOTFS=$RELEASE_ROOT/rootfs/$(printf '%s' "$MAP_NAME" | tr '[:upper:]' '[:lower:]').img
		DEVICE_PARTITION=$MAP_PARTITION
		DEVICE_IMAGE=$RELEASE_ROOT/device/MustardOS_${MAP_DEVICE}_${MUOS_VERSION}_${MUOS_CODENAME}.img
		DEVICE_BASE=$RELEASE_ROOT/base/$(printf '%s' "$MAP_DEVICE" | tr '[:upper:]' '[:lower:]').img
		break
	done <"$DEVICE_MAP"
	[ -n "$DEVICE_NAME" ] || {
		printf "Error: unknown release device: %s\n" "$DEVICE_REQUEST" >&2
		printf "Available devices: %s\n" "$(DEVICE_LIST)" >&2
		return 1
	}
	[ -f "$DEVICE_BASE" ] || { printf "Error: base image not found: %s\n" "$DEVICE_BASE" >&2; return 1; }
}

# Roux builds the frontend; its device type comes from Roux's architecture config.
ACTION_FRONTEND() {
	if [ "$BUILDER_DRY_RUN" -eq 1 ]; then
		PRINT_COMMAND "$ROUX_ROOT/roux" -a "$ROUX_ARCH" frontend
		return 0
	fi
	"$ROUX_ROOT/roux" -a "$ROUX_ARCH" frontend
}

PREPARE_PACKAGES() {
	printf '\nUpdating device package checksums\n'
	RUN_WORKER "$RELEASE_ROOT" "$SH_COMMAND" "$SCRIPT_ROOT/package.sh"
}

PARSE_ROOTFS_REUSE_OPTION() {
	REUSE_PREPARED_ROOTFS=0
	[ "$#" -eq 0 ] && return 0
	if [ "$#" -eq 1 ] && [ "$1" = --reuse-rootfs ]; then
		REUSE_PREPARED_ROOTFS=1
		return 0
	fi
	printf 'Error: expected no rootfs option or --reuse-rootfs\n' >&2
	return 1
}

PREPARE_PLATFORM_INPUT() (
	platform=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
	image=$RELEASE_ROOT/rootfs/$platform.img
	if [ "$REUSE_PREPARED_ROOTFS" -eq 1 ]; then
		[ -f "$image" ] || { printf 'Error: no prepared rootfs to reuse: %s\n' "$image" >&2; return 1; }
	elif [ -z "${ROUX_ROOT:-}" ]; then
		[ -f "$image" ] || { printf 'Error: missing platform rootfs: %s\n' "$image" >&2; return 1; }
	elif [ ! -f "$image" ]; then
		RUN_WORKER "$RELEASE_ROOT" "$SH_COMMAND" "$ROUX_ROOT/tools/workspace-rootfs.sh" "$platform" "$image"
	else
		RUN_WORKER "$RELEASE_ROOT" "$ROUX_ROOT/roux" -p "$platform" build retroarch ppsspp scummvm mupen64plus gliden64
	fi
)

PREPARE_ROOTFS_INPUTS() {
	if [ "$REUSE_PREPARED_ROOTFS" -eq 1 ]; then
		printf '\nReusing the existing prepared rootfs image\n'
		return 0
	fi
	ACTION_FRONTEND || return 1
	PREPARE_PACKAGES
}

ACTION_ROOTFS() {
	ROOTFS_PLATFORM=$1
	shift
	PARSE_ROOTFS_REUSE_OPTION "$@" || return 1
	PLATFORM_DETAILS "$ROOTFS_PLATFORM" || return 1
	PREPARE_PLATFORM_INPUT "$PLATFORM_NAME" || return 1
	PREPARE_ROOTFS_INPUTS || return 1
	IMAGE_OLD_IFS=$IFS
	IFS='
'
	set -f
	# shellcheck disable=SC2086
	set -- $PLATFORM_IMAGES
	set +f
	IFS=$IMAGE_OLD_IFS
	RUN_IMAGE_TASK "$ENV_COMMAND" "ROOTFS_SKIP_PREPARE=$REUSE_PREPARED_ROOTFS" \
		"$SH_COMMAND" "$SCRIPT_ROOT/rootfs.sh" \
		"$PLATFORM_ROOTFS" \
		"$PLATFORM_PARTITION" "$@"
}

ACTION_ROOTFS_SINGLE() {
	ROOTFS_DEVICE=$1
	shift
	PARSE_ROOTFS_REUSE_OPTION "$@" || return 1
	DEVICE_DETAILS "$ROOTFS_DEVICE" || return 1
	PREPARE_PLATFORM_INPUT "$DEVICE_PLATFORM" || return 1
	PREPARE_ROOTFS_INPUTS || return 1
	printf 'Updating %s from the %s rootfs\n' "$DEVICE_NAME" "$DEVICE_PLATFORM"
	RUN_IMAGE_TASK "$ENV_COMMAND" "ROOTFS_SKIP_PREPARE=$REUSE_PREPARED_ROOTFS" \
		"$SH_COMMAND" "$SCRIPT_ROOT/rootfs.sh" \
		"$DEVICE_ROOTFS" \
		"$DEVICE_PARTITION" "$DEVICE_IMAGE"
}

ACTION_ROOTFS_ALL() {
	REUSE_PREPARED_ROOTFS=0
	if [ "${1:-}" = --reuse-rootfs ]; then
		REUSE_PREPARED_ROOTFS=1
		shift
	fi
	for platform_name in $(PLATFORM_LIST | tr '|' ' '); do
		PREPARE_PLATFORM_INPUT "$platform_name" || return 1
	done
	PREPARE_ROOTFS_INPUTS || return 1
	RUN_IMAGE_TASK "$ENV_COMMAND" "ROOTFS_REUSE_PREPARED=$REUSE_PREPARED_ROOTFS" \
		"$SH_COMMAND" "$SCRIPT_ROOT/batch.sh" "$@"
}

ACTION_COMPRESS() {
	PLATFORM_DETAILS "$1" || return 1
	IMAGE_OLD_IFS=$IFS
	IFS='
'
	set -f
	# shellcheck disable=SC2086
	set -- $PLATFORM_IMAGES
	set +f
	IFS=$IMAGE_OLD_IFS
	RUN_WORKER "$RELEASE_ROOT" "$ENV_COMMAND" "COMPRESS_LEVEL=$COMPRESS_LEVEL" "COMPRESS_JOBS=$BUILDER_JOBS" "RELEASE_ASSET_LIMIT=$RELEASE_ASSET_LIMIT" \
		"TORRENT_DIR=$RELEASE_ROOT/torrent" \
		TRACKER_FILE="$PROJECT_CONF_ROOT/tracker.txt" "$SH_COMMAND" "$SCRIPT_ROOT/compress.sh" "$RELEASE_ROOT/compress" "$VAR_ROOT/build.id" "$@"
}

ACTION_COMPRESS_ALL() {
	PLATFORM_DETAILS ALL || return 1
	IMAGE_OLD_IFS=$IFS
	IFS='
'
	set -f
	# shellcheck disable=SC2086
	set -- $PLATFORM_IMAGES
	set +f
	IFS=$IMAGE_OLD_IFS
	RUN_WORKER "$RELEASE_ROOT" "$ENV_COMMAND" "COMPRESS_LEVEL=$COMPRESS_LEVEL" "COMPRESS_JOBS=$BUILDER_JOBS" "RELEASE_ASSET_LIMIT=$RELEASE_ASSET_LIMIT" \
		"TORRENT_DIR=$RELEASE_ROOT/torrent" \
		TRACKER_FILE="$PROJECT_CONF_ROOT/tracker.txt" "$SH_COMMAND" "$SCRIPT_ROOT/compress.sh" "$RELEASE_ROOT/compress" "$VAR_ROOT/build.id" "$@"
}

ACTION_COMPRESS_SINGLE() {
	DEVICE_DETAILS "$1" || return 1
	printf 'Compressing %s\n' "$DEVICE_NAME"
	RUN_WORKER "$RELEASE_ROOT" "$ENV_COMMAND" "COMPRESS_LEVEL=$COMPRESS_LEVEL" "COMPRESS_JOBS=$BUILDER_JOBS" "RELEASE_ASSET_LIMIT=$RELEASE_ASSET_LIMIT" \
		"TORRENT_DIR=$RELEASE_ROOT/torrent" \
		TRACKER_FILE="$PROJECT_CONF_ROOT/tracker.txt" "$SH_COMMAND" "$SCRIPT_ROOT/compress.sh" "$RELEASE_ROOT/compress" "$VAR_ROOT/build.id" "$DEVICE_IMAGE"
}

ACTION_COMPRESS_SELECTED() {
	COMPRESS_IMAGES=
	for COMPRESS_DEVICE in "$@"; do
		DEVICE_DETAILS "$COMPRESS_DEVICE" || return 1
		COMPRESS_IMAGES="${COMPRESS_IMAGES}${COMPRESS_IMAGES:+
}$DEVICE_IMAGE"
	done
	[ -n "$COMPRESS_IMAGES" ] || { printf 'Error: no release images were selected for compression\n' >&2; return 1; }
	COMPRESS_OLD_IFS=$IFS
	IFS='
'
	set -f
	# shellcheck disable=SC2086
	set -- $COMPRESS_IMAGES
	set +f
	IFS=$COMPRESS_OLD_IFS
	RUN_WORKER "$RELEASE_ROOT" "$ENV_COMMAND" "COMPRESS_LEVEL=$COMPRESS_LEVEL" "COMPRESS_JOBS=$BUILDER_JOBS" "RELEASE_ASSET_LIMIT=$RELEASE_ASSET_LIMIT" \
		"TORRENT_DIR=$RELEASE_ROOT/torrent" \
		TRACKER_FILE="$PROJECT_CONF_ROOT/tracker.txt" "$SH_COMMAND" "$SCRIPT_ROOT/compress.sh" "$RELEASE_ROOT/compress" "$VAR_ROOT/build.id" "$@"
}

ACTION_PACKAGES() {
	PREPARE_PACKAGES
}

ACTION_VERIFY_SINGLE() {
	DEVICE_DETAILS "$1" || return 1
	RUN_IMAGE_TASK "$SH_COMMAND" "$SCRIPT_ROOT/verify.sh" "$DEVICE_IMAGE" "$DEVICE_PARTITION"
}

ACTION_VERIFY_ALL() {
	VERIFY_MAP=$PROJECT_CONF_ROOT/image.conf
	set --
	while IFS='|' read -r VERIFY_PLATFORM VERIFY_DEVICE VERIFY_PARTITION; do
		case "$VERIFY_PLATFORM" in ''|'#'*) continue ;; esac
		case "$VERIFY_DEVICE" in ''|*[!A-Za-z0-9._-]*) printf "Error: invalid device name in image mapping: %s\n" "$VERIFY_DEVICE" >&2; return 1 ;; esac
		case "$VERIFY_PARTITION" in ''|*[!0-9]*) printf "Error: invalid partition in image mapping: %s\n" "$VERIFY_PLATFORM" >&2; return 1 ;; esac
		set -- "$@" "$RELEASE_ROOT/device/MustardOS_${VERIFY_DEVICE}_${MUOS_VERSION}_${MUOS_CODENAME}.img" "$VERIFY_PARTITION"
	done <"$VERIFY_MAP"
	[ "$#" -gt 0 ] || { printf 'Error: no release images are mapped\n' >&2; return 1; }
	RUN_IMAGE_TASK "$SH_COMMAND" "$SCRIPT_ROOT/verify.sh" "$@"
}

ACTION_BASE_CLEAN() {
	BASE_ROOT=$RELEASE_ROOT/base
	set --
	for BASE_IMAGE in "$BASE_ROOT"/*.img; do
		[ -f "$BASE_IMAGE" ] && set -- "$@" "$BASE_IMAGE"
	done
	[ "$#" -gt 0 ] || { printf 'Error: no base images found in %s\n' "$BASE_ROOT" >&2; return 1; }
	for BASE_IMAGE in "$@"; do
		if [ "$BUILDER_DRY_RUN" -eq 1 ]; then
			PRINT_COMMAND python3 "$SCRIPT_ROOT/image.py" clean "$BASE_IMAGE"
			PRINT_COMMAND fallocate --dig-holes "$BASE_IMAGE"
			continue
		fi
		BASE_CLEARED=$(python3 "$SCRIPT_ROOT/image.py" clean "$BASE_IMAGE") || return 1
		fallocate --dig-holes "$BASE_IMAGE" || return 1
		printf '%s: cleared %s bytes\n' "${BASE_IMAGE##*/}" "$BASE_CLEARED"
	done
}

ACTION_MAINTENANCE() {
	MAINTENANCE_ACTION=$1
	shift
	case "$MAINTENANCE_ACTION" in
		translations) RUN_WORKER "$RELEASE_ROOT" "$SH_COMMAND" "$SCRIPT_ROOT/translation.sh" "$@" ;;
		language-source) RUN_WORKER "$RELEASE_ROOT" "$SH_COMMAND" "$SCRIPT_ROOT/language.sh" "$@" ;;
		cheats) RUN_WORKER "$RELEASE_ROOT" "$SH_COMMAND" "$SCRIPT_ROOT/cheat.sh" "$@" ;;
		portmaster) RUN_WORKER "$RELEASE_ROOT" "$SH_COMMAND" "$SCRIPT_ROOT/portmaster.sh" "$@" ;;
		*) printf "Error: unknown maintenance action: %s\n" "$MAINTENANCE_ACTION" >&2; return 1 ;;
	esac
}

ACTION_TOOL() {
	TOOL_ACTION=$1
	shift
	TOOL_INTERPRETER=$SH_COMMAND
	case "$TOOL_ACTION" in
		retroarch) TOOL_SCRIPT=build_retroarch.sh ;;
		ppsspp) TOOL_SCRIPT=build_ppsspp.sh ;;
		scummvm) TOOL_SCRIPT=build_scummvm.sh ;;
		mupen64plus) TOOL_SCRIPT=build_mupen64plussa.sh; TOOL_INTERPRETER=$BASH_SHELL ;;
		mke2fs) TOOL_SCRIPT=build_mke2fs.sh ;;
		*) printf "Error: unknown tool build: %s\n" "$TOOL_ACTION" >&2; return 1 ;;
	esac
	RUN_WORKER "$TOOL_ROOT" "$ENV_COMMAND" "XTOOL=$MUOS_TOOLCHAIN_ROOT" "$TOOL_INTERPRETER" "$TOOL_ROOT/$TOOL_SCRIPT" "$@"
}

RUN_ACTION_DISPATCH() {
	ACTION_NAME=$1
	shift
	case "$ACTION_NAME" in
		frontend) ACTION_FRONTEND "$@" ;;
		rootfs)
			if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then printf 'Usage: rootfs PLATFORM [--reuse-rootfs]\n' >&2; return 1; fi
			ACTION_ROOTFS "$@"
			;;
		rootfs-single)
			if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then printf 'Usage: rootfs-single DEVICE [--reuse-rootfs]\n' >&2; return 1; fi
			ACTION_ROOTFS_SINGLE "$@"
			;;
		rootfs-all)
			if [ "$#" -gt 1 ] || { [ "$#" -eq 1 ] && [ "$1" != --reuse-rootfs ]; }; then
				printf 'Usage: rootfs-all [--reuse-rootfs]\n' >&2
				return 1
			fi
			ACTION_ROOTFS_ALL "$@"
			;;
		compress) [ "$#" -eq 1 ] || { printf 'Usage: compress PLATFORM\n' >&2; return 1; }; ACTION_COMPRESS "$1" ;;
		compress-single) [ "$#" -eq 1 ] || { printf 'Usage: compress-single DEVICE\n' >&2; return 1; }; ACTION_COMPRESS_SINGLE "$1" ;;
		compress-all) [ "$#" -eq 0 ] || { printf 'Usage: compress-all\n' >&2; return 1; }; ACTION_COMPRESS_ALL ;;
		base-clean) [ "$#" -eq 0 ] || { printf 'Usage: base-clean\n' >&2; return 1; }; ACTION_BASE_CLEAN ;;
		packages) [ "$#" -eq 0 ] || { printf 'Usage: packages\n' >&2; return 1; }; ACTION_PACKAGES ;;
		verify-single) [ "$#" -eq 1 ] || { printf 'Usage: verify-single DEVICE\n' >&2; return 1; }; ACTION_VERIFY_SINGLE "$1" ;;
		verify-all) [ "$#" -eq 0 ] || { printf 'Usage: verify-all\n' >&2; return 1; }; ACTION_VERIFY_ALL ;;
		maintenance) [ "$#" -gt 0 ] || { printf 'Usage: maintenance ACTION [arguments]\n' >&2; return 1; }; ACTION_MAINTENANCE "$@" ;;
		tool) [ "$#" -gt 0 ] || { printf 'Usage: tool NAME [device]\n' >&2; return 1; }; ACTION_TOOL "$@" ;;
		*) printf "Error: unknown builder action: %s\n" "$ACTION_NAME" >&2; return 1 ;;
	esac
}

RUN_ACTION() {
	case "$1" in
		rootfs|rootfs-single|rootfs-all|verify-single|verify-all) ELEVATE_START || return 1 ;;
	esac
	RUN_ACTION_ELEVATED "$@"
	ACTION_RESULT=$?
	ELEVATE_STOP
	return "$ACTION_RESULT"
}

RUN_ACTION_ELEVATED() {
	if [ "$BUILDER_DRY_RUN" -eq 1 ]; then
		RUN_ACTION_DISPATCH "$@"
		return $?
	fi

	ACTION_TITLE=$1
	case "$ACTION_TITLE" in
		frontend) ACTION_TITLE='Building Frontend' ;;
		rootfs|rootfs-single|rootfs-all) ACTION_TITLE='Building Release Images' ;;
		compress|compress-single|compress-all) ACTION_TITLE='Compressing Release Images' ;;
		base-clean) ACTION_TITLE='Cleaning Base Images' ;;
		packages) ACTION_TITLE='Preparing Device Checksums' ;;
		verify-single|verify-all) ACTION_TITLE='Verifying Release Images' ;;
		maintenance) ACTION_TITLE='Updating Release Data' ;;
		tool) ACTION_TITLE='Building System Tool' ;;
		*) ACTION_TITLE='MustardOS Builder' ;;
	esac
	UI_RUN_ACTION "$ACTION_TITLE" RUN_ACTION_DISPATCH "$@"
}

LIST_ACTIONS() {
	ACTION_PLATFORMS=$(PLATFORM_LIST)
	ACTION_DEVICES=$(DEVICE_LIST)
	cat <<EOF
frontend
rootfs $ACTION_PLATFORMS [--reuse-rootfs]
rootfs-single $ACTION_DEVICES [--reuse-rootfs]
rootfs-all [--reuse-rootfs]
compress $ACTION_PLATFORMS
compress-single $ACTION_DEVICES
compress-all
base-clean
packages
verify-single $ACTION_DEVICES
verify-all
maintenance translations|language-source|cheats|portmaster
tool retroarch|ppsspp|scummvm|mupen64plus DEVICE
tool mke2fs
EOF
}

BUILDER_USAGE() {
	cat <<EOF
MustardOS Builder

Usage:
  $BUILDER_ROOT/build.sh
  $BUILDER_ROOT/build.sh list
  $BUILDER_ROOT/build.sh run ACTION [arguments]

Configuration:
  $BUILDER_SETTINGS

Set BUILDER_DRY_RUN=1 to print a workflow without executing it.
EOF
}
