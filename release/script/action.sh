#!/bin/sh

PLATFORM_DETAILS() {
	PLATFORM_REQUEST=$1
	PLATFORM_MAP=$PROJECT_CONF_ROOT/image.conf
	PLATFORM_NAME=
	PLATFORM_ROOTFS=
	PLATFORM_PARTITION=
	PLATFORM_IMAGES=
	[ -r "$PLATFORM_MAP" ] || {
		printf "Image mapping not found: %s\n" "$PLATFORM_MAP" >&2
		return 1
	}
	while IFS='|' read -r MAP_NAME MAP_DEVICE MAP_PARTITION; do
		case "$MAP_NAME" in ''|'#'*) continue ;; esac
		case "$MAP_NAME" in *[!A-Z0-9_]*) printf "Invalid platform name in image mapping: %s\n" "$MAP_NAME" >&2; return 1 ;; esac
		[ "$PLATFORM_REQUEST" = ALL ] || [ "$MAP_NAME" = "$PLATFORM_REQUEST" ] || continue
		case "$MAP_DEVICE" in ''|*[!A-Za-z0-9._-]*) printf "Invalid device name in image mapping: %s\n" "$MAP_DEVICE" >&2; return 1 ;; esac
		case "$MAP_PARTITION" in ''|*[!0-9]*) printf "Invalid partition in image mapping: %s\n" "$MAP_NAME" >&2; return 1 ;; esac
		MAP_ROOTFS_PATH=$RELEASE_ROOT/rootfs/$(printf '%s' "$MAP_NAME" | tr '[:upper:]' '[:lower:]').img
		MAP_IMAGE_PATH=$RELEASE_ROOT/device/MustardOS_${MAP_DEVICE}_${MUOS_VERSION}_${MUOS_CODENAME}.img
		MAP_BASE_PATH=$RELEASE_ROOT/base/$(printf '%s' "$MAP_DEVICE" | tr '[:upper:]' '[:lower:]').img
		[ -f "$MAP_BASE_PATH" ] || { printf "Base image not found: %s\n" "$MAP_BASE_PATH" >&2; return 1; }
		if [ "$PLATFORM_REQUEST" != ALL ]; then
			if [ -n "$PLATFORM_ROOTFS" ] && { [ "$PLATFORM_ROOTFS" != "$MAP_ROOTFS_PATH" ] || [ "$PLATFORM_PARTITION" != "$MAP_PARTITION" ]; }; then
				printf "Inconsistent mapping for platform: %s\n" "$MAP_NAME" >&2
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
		printf "Unknown release platform: %s\n" "$PLATFORM_REQUEST" >&2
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
		printf "Image mapping not found: %s\n" "$DEVICE_MAP" >&2
		return 1
	}
	DEVICE_WANTED=$(printf '%s' "$DEVICE_REQUEST" | tr '[:lower:]' '[:upper:]')
	while IFS='|' read -r MAP_NAME MAP_DEVICE MAP_PARTITION; do
		case "$MAP_NAME" in ''|'#'*) continue ;; esac
		case "$MAP_NAME" in *[!A-Z0-9_]*) printf "Invalid platform name in image mapping: %s\n" "$MAP_NAME" >&2; return 1 ;; esac
		case "$MAP_DEVICE" in ''|*[!A-Za-z0-9._-]*) printf "Invalid device name in image mapping: %s\n" "$MAP_DEVICE" >&2; return 1 ;; esac
		case "$MAP_PARTITION" in ''|*[!0-9]*) printf "Invalid partition in image mapping: %s\n" "$MAP_NAME" >&2; return 1 ;; esac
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
		printf "Unknown release device: %s\n" "$DEVICE_REQUEST" >&2
		printf "Available devices: %s\n" "$(DEVICE_LIST)" >&2
		return 1
	}
	[ -f "$DEVICE_BASE" ] || { printf "Base image not found: %s\n" "$DEVICE_BASE" >&2; return 1; }
}

ACTION_FRONTEND() {
	if [ "$BUILDER_DRY_RUN" -eq 1 ]; then
		PRINT_COMMAND cd "$FRONTEND_ROOT"
		PRINT_COMMAND "$ENV_COMMAND" "DEVICE=$FRONTEND_DEVICE" "BUILD=$FRONTEND_BUILD" "DEBUG=$FRONTEND_DEBUG" "XTOOL=$MUOS_TOOLCHAIN_ROOT" "$SH_COMMAND" ./build.sh make "-j$BUILDER_JOBS"
		return 0
	fi
	(
		cd "$FRONTEND_ROOT" || exit 1
		DEVICE=$FRONTEND_DEVICE BUILD=$FRONTEND_BUILD DEBUG=$FRONTEND_DEBUG XTOOL=$MUOS_TOOLCHAIN_ROOT \
			"$SH_COMMAND" ./build.sh make "-j$BUILDER_JOBS"
	)
}

PREPARE_PACKAGES() {
	printf '\nUpdating and signing device packages\n'
	RUN_WORKER "$RELEASE_ROOT" "$SH_COMMAND" "$SCRIPT_ROOT/package.sh"
}

PREPARE_SIGNATURES() {
	printf '\nRebuilding frontend verification data\n'
	ACTION_FRONTEND || return 1
	PREPARE_PACKAGES
}

CORE_ARCHITECTURE_FOR_FRONTEND() {
	case "$FRONTEND_DEVICE" in
		ARM64*) printf 'aarch64' ;;
		ARM32*) printf 'armhf' ;;
		X86_64) printf 'x86_64' ;;
		RISCV64) printf 'riscv64' ;;
		NATIVE)
			case "$(uname -m)" in
				aarch64 | arm64) printf 'aarch64' ;;
				armv7* | armv6*) printf 'armhf' ;;
				x86_64 | amd64) printf 'x86_64' ;;
				i?86) printf 'x86' ;;
				riscv64) printf 'riscv64' ;;
				*) printf 'Unsupported native core architecture: %s\n' "$(uname -m)" >&2; return 1 ;;
			esac
			;;
		*)
			printf 'Cannot select release cores for frontend target: %s\n' "$FRONTEND_DEVICE" >&2
			return 1
			;;
	esac
}

PREPARE_BASE_CORES() {
	CORE_ARCHITECTURE=${1:-}
	[ -n "$CORE_ARCHITECTURE" ] || CORE_ARCHITECTURE=$(CORE_ARCHITECTURE_FOR_FRONTEND) || return 1
	case "$CORE_ARCHITECTURE" in
		aarch64 | armhf | x86_64 | x86 | riscv64) ;;
		*) printf 'Unsupported core architecture: %s\n' "$CORE_ARCHITECTURE" >&2; return 1 ;;
	esac

	printf '\nDownloading and verifying %s release cores and assignments\n' "$CORE_ARCHITECTURE"
	RUN_WORKER "$RELEASE_ROOT" "$ENV_COMMAND" \
		"MUOS_CORE_ARCHITECTURE=$CORE_ARCHITECTURE" \
		"MUOS_CORE_PUBLIC_KEY=$MUOS_SIGNING_ROOT/core-ed25519-public.pem" \
		"MUOS_REPO_ROOT=$MUOS_REPO_ROOT" \
		"MUOS_RELEASE_ROOT=$RELEASE_ROOT" \
		"$SH_COMMAND" "$SCRIPT_ROOT/core.sh"
}

PARSE_ROOTFS_REUSE_OPTION() {
	REUSE_PREPARED_ROOTFS=0
	[ "$#" -eq 0 ] && return 0
	if [ "$#" -eq 1 ] && [ "$1" = --reuse-rootfs ]; then
		REUSE_PREPARED_ROOTFS=1
		return 0
	fi
	printf 'Expected no rootfs option or --reuse-rootfs\n' >&2
	return 1
}

PREPARE_PLATFORM_INPUT() (
	platform=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
	image=$RELEASE_ROOT/rootfs/$platform.img
	if [ "$REUSE_PREPARED_ROOTFS" -eq 1 ]; then
		[ -f "$image" ] || { printf 'No prepared rootfs to reuse: %s\n' "$image" >&2; return 1; }
	elif [ -z "${ROUX_ROOT:-}" ]; then
		[ -f "$image" ] || { printf 'Missing platform rootfs: %s\n' "$image" >&2; return 1; }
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
	PREPARE_SIGNATURES
	PREPARE_BASE_CORES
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
	[ -n "$COMPRESS_IMAGES" ] || { printf 'No release images were selected for compression\n' >&2; return 1; }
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
	PREPARE_SIGNATURES
}

ACTION_UPDATE() {
	UPDATE_ARCHITECTURE=$(CORE_ARCHITECTURE_FOR_FRONTEND) || return 1
	update_system=$RELEASE_ROOT/update/opt/muos/config/system
	mkdir -p "$update_system"
	[ -f "$update_system/version" ] || printf '%s_%s\n' "$MUOS_VERSION" "$MUOS_CODENAME" >"$update_system/version"
	if [ ! -f "$update_system/build" ]; then
		update_build=$(git -C "$MUOS_REPO_ROOT/internal" rev-parse --short HEAD) || return 1
		printf '%s\n' "$update_build" >"$update_system/build"
	fi
	cp "$BUILDER_ROOT/update.sh" "$RELEASE_ROOT/update/opt/update.sh"
	chmod 755 "$RELEASE_ROOT/update/opt/update.sh"
	RUN_WORKER "$RELEASE_ROOT" "$SH_COMMAND" "$SCRIPT_ROOT/update.sh" \
		"$RELEASE_ROOT/update" "$MUOS_REPO_ROOT/internal" "$MUOS_REPO_ROOT/extra" "$UPDATE_ARCHITECTURE"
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
		case "$VERIFY_DEVICE" in ''|*[!A-Za-z0-9._-]*) printf "Invalid device name in image mapping: %s\n" "$VERIFY_DEVICE" >&2; return 1 ;; esac
		case "$VERIFY_PARTITION" in ''|*[!0-9]*) printf "Invalid partition in image mapping: %s\n" "$VERIFY_PLATFORM" >&2; return 1 ;; esac
		set -- "$@" "$RELEASE_ROOT/device/MustardOS_${VERIFY_DEVICE}_${MUOS_VERSION}_${MUOS_CODENAME}.img" "$VERIFY_PARTITION"
	done <"$VERIFY_MAP"
	[ "$#" -gt 0 ] || { printf 'No release images are mapped\n' >&2; return 1; }
	RUN_IMAGE_TASK "$SH_COMMAND" "$SCRIPT_ROOT/verify.sh" "$@"
}

ACTION_BASE_CLEAN() {
	BASE_ROOT=$RELEASE_ROOT/base
	set --
	for BASE_IMAGE in "$BASE_ROOT"/*.img; do
		[ -f "$BASE_IMAGE" ] && set -- "$@" "$BASE_IMAGE"
	done
	[ "$#" -gt 0 ] || { printf 'No base images found in %s\n' "$BASE_ROOT" >&2; return 1; }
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
		base-cores)
			[ "$#" -le 1 ] || { printf 'Usage: maintenance base-cores [ARCHITECTURE]\n' >&2; return 1; }
			PREPARE_BASE_CORES "${1:-}"
			;;
		cheats) RUN_WORKER "$RELEASE_ROOT" "$SH_COMMAND" "$SCRIPT_ROOT/cheat.sh" "$@" ;;
		portmaster) RUN_WORKER "$RELEASE_ROOT" "$SH_COMMAND" "$SCRIPT_ROOT/portmaster.sh" "$@" ;;
		*) printf "Unknown maintenance action: %s\n" "$MAINTENANCE_ACTION" >&2; return 1 ;;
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
		*) printf "Unknown tool build: %s\n" "$TOOL_ACTION" >&2; return 1 ;;
	esac
	RUN_WORKER "$TOOL_ROOT" "$ENV_COMMAND" "XTOOL=$MUOS_TOOLCHAIN_ROOT" "$TOOL_INTERPRETER" "$TOOL_ROOT/$TOOL_SCRIPT" "$@"
}

LOAD_UPLOAD_SETTINGS() {
	UPLOAD_PROVIDER=$1
	UPLOAD_SETTINGS=$LOCAL_CONF_ROOT/$UPLOAD_PROVIDER.conf
	[ -r "$UPLOAD_SETTINGS" ] || {
		printf "Upload settings not found: %s\n" "$UPLOAD_SETTINGS" >&2
		return 1
	}
	# shellcheck source=/dev/null
	. "$UPLOAD_SETTINGS"
}

VALIDATE_UPLOAD_SETTINGS() {
	UPLOAD_PROVIDER=$1
	case "$UPLOAD_PROVIDER" in
		gofile|mega) ;;
		*) printf "Unknown upload provider: %s\n" "$UPLOAD_PROVIDER" >&2; return 1 ;;
	esac
	LOAD_UPLOAD_SETTINGS "$UPLOAD_PROVIDER" || return 1
	case "$UPLOAD_PROVIDER" in
		gofile)
			command -v curl >/dev/null 2>&1 || {
				printf "Missing required command: curl\n" >&2
				return 1
			}
			if [ -z "${GOFILE_API_TOKEN:-}" ] || [ -z "${GOFILE_FOLDER_ID:-}" ]; then
				printf "Complete %s before uploading.\n" "$LOCAL_CONF_ROOT/gofile.conf" >&2
				return 1
			fi
			;;
		mega)
			for MEGA_COMMAND in mega-login mega-put mega-whoami; do
				command -v "$MEGA_COMMAND" >/dev/null 2>&1 || {
					printf "Missing required command: %s\n" "$MEGA_COMMAND" >&2
					return 1
				}
			done
			[ -n "${MEGA_PATH:-}" ] || {
				printf "Complete %s before uploading.\n" "$LOCAL_CONF_ROOT/mega.conf" >&2
				return 1
			}
			;;
	esac
}

ACTION_UPLOAD() {
	UPLOAD_PROVIDER=$1
	shift
	VALIDATE_UPLOAD_SETTINGS "$UPLOAD_PROVIDER" || return 1
	UPLOAD_FILES=
	if [ "$#" -gt 0 ]; then
		[ -r "$VAR_ROOT/build.id" ] || { printf "Build ID not found: %s\n" "$VAR_ROOT/build.id" >&2; return 1; }
		UPLOAD_BUILD_ID=$(tr -d '\r\n' <"$VAR_ROOT/build.id")
		for UPLOAD_DEVICE in "$@"; do
			DEVICE_DETAILS "$UPLOAD_DEVICE" || return 1
			UPLOAD_IMAGE_NAME=${DEVICE_IMAGE##*/}
			UPLOAD_IMAGE_STEM=${UPLOAD_IMAGE_NAME%.img}
			UPLOAD_FILE=$RELEASE_ROOT/compress/${UPLOAD_IMAGE_STEM}-$UPLOAD_BUILD_ID.img.xz
			if [ "$BUILDER_DRY_RUN" -ne 1 ] && [ ! -f "$UPLOAD_FILE" ]; then
				printf "Compressed image not found: %s\n" "$UPLOAD_FILE" >&2
				return 1
			fi
			UPLOAD_FILES="${UPLOAD_FILES}${UPLOAD_FILES:+
}$UPLOAD_FILE"
		done
	fi
	UPLOAD_OLD_IFS=$IFS
	IFS='
'
	set -f
	# shellcheck disable=SC2086
	set -- $UPLOAD_FILES
	set +f
	IFS=$UPLOAD_OLD_IFS
	UPLOAD_HASH_FILE=
	UPLOAD_HASH_TEMP=
	if [ "$#" -gt 0 ] && [ "$BUILDER_DRY_RUN" -ne 1 ]; then
		mkdir -p /tmp/mustardos
		UPLOAD_HASH_TEMP=$(mktemp -d /tmp/mustardos/upload.XXXXXX)
		UPLOAD_HASH_FILE=$UPLOAD_HASH_TEMP/hash.txt
		for UPLOAD_FILE in "$@"; do
			UPLOAD_HASH=$(sha256sum "$UPLOAD_FILE")
			UPLOAD_HASH=${UPLOAD_HASH%% *}
			printf '%s  %s\n' "$UPLOAD_HASH" "${UPLOAD_FILE##*/}" >>"$UPLOAD_HASH_FILE"
		done
	fi
	UPLOAD_RESULT=0
	case "$UPLOAD_PROVIDER" in
		gofile)
			if [ "$BUILDER_DRY_RUN" -eq 1 ]; then
				PRINT_COMMAND "$SH_COMMAND" "$SCRIPT_ROOT/gofile.sh" '[REDACTED]' "$RELEASE_ROOT/compress" '[REDACTED]' "$@"
			else
				RUN_WORKER "$RELEASE_ROOT" "$ENV_COMMAND" "UPLOAD_HASH_FILE=$UPLOAD_HASH_FILE" \
					"$SH_COMMAND" "$SCRIPT_ROOT/gofile.sh" "$GOFILE_API_TOKEN" "$RELEASE_ROOT/compress" "$GOFILE_FOLDER_ID" "$@" || UPLOAD_RESULT=$?
			fi
			;;
		mega)
			MEGA_TARGET=$MEGA_PATH${MEGA_DEST:+/$MEGA_DEST}
			if [ "$BUILDER_DRY_RUN" -eq 1 ]; then
				PRINT_COMMAND "$SH_COMMAND" "$SCRIPT_ROOT/mega.sh" '[REDACTED]' '[REDACTED]' "$RELEASE_ROOT/compress" "$MEGA_TARGET" "$@"
			else
				RUN_WORKER "$RELEASE_ROOT" "$ENV_COMMAND" "UPLOAD_HASH_FILE=$UPLOAD_HASH_FILE" \
					"$SH_COMMAND" "$SCRIPT_ROOT/mega.sh" "${MEGA_USER:-}" "${MEGA_PASS:-}" "$RELEASE_ROOT/compress" "$MEGA_TARGET" "$@" || UPLOAD_RESULT=$?
			fi
			;;
	esac
	[ -z "$UPLOAD_HASH_FILE" ] || rm -f "$UPLOAD_HASH_FILE"
	[ -z "$UPLOAD_HASH_TEMP" ] || rmdir "$UPLOAD_HASH_TEMP"
	return "$UPLOAD_RESULT"
}

ACTION_BULK() {
	BULK_PROVIDER=$1
	shift
	VALIDATE_UPLOAD_SETTINGS "$BULK_PROVIDER" || return 1
	BULK_REUSE_PREPARED=0
	if [ "${1:-}" = --reuse-rootfs ]; then
		BULK_REUSE_PREPARED=1
		shift
	fi
	if [ "$#" -eq 0 ]; then
		BULK_DEVICES=$(DEVICE_LIST | tr '|' ' ')
		# shellcheck disable=SC2086
		set -- $BULK_DEVICES
	fi

	if [ "$BULK_REUSE_PREPARED" -eq 1 ]; then
		printf '\n[1/3] Reusing prepared rootfs images and building selected images\n'
		ACTION_ROOTFS_ALL --reuse-rootfs "$@" || return 1
	else
		printf '\n[1/3] Refreshing every rootfs and building selected images\n'
		ACTION_ROOTFS_ALL "$@" || return 1
	fi
	printf '\n[2/3] Compressing selected release images\n'
	ACTION_COMPRESS_SELECTED "$@" || return 1
	printf '\n[3/3] Uploading selected release images through %s\n' "$BULK_PROVIDER"
	ACTION_UPLOAD "$BULK_PROVIDER" "$@" || return 1
	printf '\nBulk release workflow complete.\n'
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
		update) [ "$#" -eq 0 ] || { printf 'Usage: update\n' >&2; return 1; }; ACTION_UPDATE ;;
		verify-single) [ "$#" -eq 1 ] || { printf 'Usage: verify-single DEVICE\n' >&2; return 1; }; ACTION_VERIFY_SINGLE "$1" ;;
		verify-all) [ "$#" -eq 0 ] || { printf 'Usage: verify-all\n' >&2; return 1; }; ACTION_VERIFY_ALL ;;
		maintenance) [ "$#" -gt 0 ] || { printf 'Usage: maintenance ACTION [arguments]\n' >&2; return 1; }; ACTION_MAINTENANCE "$@" ;;
		tool) [ "$#" -gt 0 ] || { printf 'Usage: tool NAME [device]\n' >&2; return 1; }; ACTION_TOOL "$@" ;;
		upload) [ "$#" -eq 1 ] || { printf 'Usage: upload gofile|mega\n' >&2; return 1; }; ACTION_UPLOAD "$1" ;;
		bulk) [ "$#" -ge 1 ] || { printf 'Usage: bulk gofile|mega [--reuse-rootfs] [DEVICE...]\n' >&2; return 1; }; ACTION_BULK "$@" ;;
		*) printf "Unknown builder action: %s\n" "$ACTION_NAME" >&2; return 1 ;;
	esac
}

RUN_ACTION() {
	case "$1" in
		rootfs|rootfs-single|rootfs-all|verify-single|verify-all|bulk) ELEVATE_START || return 1 ;;
	esac
	RUN_ACTION_ELEVATED "$@"
	ACTION_RESULT=$?
	ELEVATE_STOP
	return "$ACTION_RESULT"
}

RUN_ACTION_ELEVATED() {
	if [ "$UI_COMMAND" = terminal ] || [ "$BUILDER_DRY_RUN" -eq 1 ]; then
		RUN_ACTION_DISPATCH "$@"
		return $?
	fi

	ACTION_TITLE=$1
	case "$ACTION_TITLE" in
		frontend) ACTION_TITLE='Building Frontend' ;;
		rootfs|rootfs-single|rootfs-all) ACTION_TITLE='Building Release Images' ;;
		compress|compress-single|compress-all) ACTION_TITLE='Compressing Release Images' ;;
		base-clean) ACTION_TITLE='Cleaning Base Images' ;;
		packages) ACTION_TITLE='Preparing Release Signatures' ;;
		update) ACTION_TITLE='Creating Update Archive' ;;
		verify-single|verify-all) ACTION_TITLE='Verifying Release Images' ;;
		maintenance) ACTION_TITLE='Updating Release Data' ;;
		tool) ACTION_TITLE='Building System Tool' ;;
		upload) ACTION_TITLE='Uploading Release Images' ;;
		bulk) ACTION_TITLE='Building and Uploading Release' ;;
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
update
verify-single $ACTION_DEVICES
verify-all
maintenance translations|language-source|base-cores [ARCHITECTURE]|cheats|portmaster
tool retroarch|ppsspp|scummvm|mupen64plus DEVICE
tool mke2fs
upload gofile|mega
bulk gofile|mega [--reuse-rootfs] [DEVICE...]
EOF
}

BUILDER_USAGE() {
	cat <<EOF
MustardOS Builder

Usage:
  $BUILDER_ROOT/build.sh
  $BUILDER_ROOT/build.sh list
  $BUILDER_ROOT/build.sh run ACTION [arguments]
  $BUILDER_ROOT/build.sh bulk gofile|mega [--reuse-rootfs] [DEVICE...]

Configuration:
  $BUILDER_SETTINGS

Set BUILDER_DRY_RUN=1 to print a workflow without executing it.
EOF
}
