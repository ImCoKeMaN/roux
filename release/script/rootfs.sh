#!/bin/sh
set -eu

SCRIPT_ROOT=$(CDPATH='' cd "$(dirname "$0")" && pwd)
RELEASE_ROOT=${MUOS_RELEASE_ROOT:-$(CDPATH='' cd "$SCRIPT_ROOT/.." && pwd)}
. "$SCRIPT_ROOT/progress.sh"
. "$SCRIPT_ROOT/memory.sh"
. "$SCRIPT_ROOT/settings.sh"
MUOS_REPO_ROOT=${MUOS_REPO_ROOT:?MUOS_REPO_ROOT is required}
MUOS_VERSION=${MUOS_VERSION:?MUOS_VERSION is required}
MUOS_CODENAME=${MUOS_CODENAME:?MUOS_CODENAME is required}
MUOS_RELEASE_KEYS=${MUOS_RELEASE_KEYS:-$MUOS_REPO_ROOT/signing}
MUOS_SIGNING_KEY=${MUOS_SIGNING_KEY:-$MUOS_RELEASE_KEYS/andromeda-ed25519-private.pem}
MUOS_PUBLIC_KEY=${MUOS_PUBLIC_KEY:-$MUOS_RELEASE_KEYS/andromeda-ed25519-public.pem}
INTERNAL_REPO=$MUOS_REPO_ROOT/internal
FRONTEND_REPO=$MUOS_REPO_ROOT/frontend
SH_COMMAND=${SH_COMMAND:-$(command -v sh)}

RUN_ROOT() {
	if [ "$(id -u)" -eq 0 ]; then
		"$@"
	else
		sudo "$@"
	fi
}
STAMP_SCRIPT=$SCRIPT_ROOT/stamp.sh
IMAGE_TOOL=$SCRIPT_ROOT/image.py
BASE_DIR=$RELEASE_ROOT/base
USERDATA_IMAGE=$RELEASE_ROOT/user/userdata.img
BUILD_ID_FILE=$RELEASE_ROOT/var/build.id
CORE_DIR=$RELEASE_ROOT/core
CORE_DOWNLOAD_ONLY=${MUOS_PROJECT_CONF:?MUOS_PROJECT_CONF is required}/core-download-only
BUILD_OWNER=${BUILD_OWNER:-${SUDO_USER:-$(id -un)}}
BUILD_GROUP=${BUILD_GROUP:-$(id -gn "$BUILD_OWNER")}
MOUNT_POINT=
MOUNTED=0
STAGE_DIRECTORY=
TREE_CACHE=
OPT_STAGE=

REQUIRE_CMDS() {
	for COMMAND_NAME in "$@"; do
		command -v "$COMMAND_NAME" >/dev/null 2>&1 || {
			printf "Missing required command: %s\n" "$COMMAND_NAME" >&2
			exit 1
		}
	done
}

NORMALISE_ROOTFS_OWNERSHIP() {
	RUN_ROOT chmod 0755 "$MOUNT_POINT"
	RUN_ROOT find "$MOUNT_POINT" -xdev \( ! -uid 0 -o ! -gid 0 \) -exec chown -h 0:0 {} +

	OWNERSHIP_LEFT=$(RUN_ROOT find "$MOUNT_POINT" -xdev \( ! -uid 0 -o ! -gid 0 \) -print | head -n 5)
	if [ -n "$OWNERSHIP_LEFT" ]; then
		printf "Rootfs still has entries not owned by root:root:\n%s\n" "$OWNERSHIP_LEFT" >&2
		return 1
	fi
}

MOUNT_IMAGE() {
	MOUNT_IMAGE_PATH=$1
	MOUNT_POINT=$(mktemp -d)
	if ! RUN_ROOT mount -o loop,rw "$MOUNT_IMAGE_PATH" "$MOUNT_POINT"; then
		rmdir "$MOUNT_POINT"
		MOUNT_POINT=
		printf "Unable to mount image: %s\n" "$MOUNT_IMAGE_PATH" >&2
		return 1
	fi
	MOUNTED=1
}

UNMOUNT_IMAGE() {
	[ "$MOUNTED" -eq 1 ] || return 0
	RUN_ROOT umount "$MOUNT_POINT"
	MOUNTED=0
	rmdir "$MOUNT_POINT"
	MOUNT_POINT=
}

CLEAN_UP() {
	EXIT_STATUS=$?
	trap - EXIT HUP INT TERM
	if [ "$MOUNTED" -eq 1 ]; then
		RUN_ROOT umount "$MOUNT_POINT" >/dev/null 2>&1 || true
	fi
	[ -z "$MOUNT_POINT" ] || rmdir "$MOUNT_POINT" >/dev/null 2>&1 || true
	[ -z "$STAGE_DIRECTORY" ] || rm -rf "$STAGE_DIRECTORY"
	[ -z "$OPT_STAGE" ] || rm -rf "$OPT_STAGE"
	[ -z "$TREE_CACHE" ] || rm -f "$TREE_CACHE"
	exit "$EXIT_STATUS"
}

PRUNE_EMULATORS() {
	PRUNE_SHARE=$1
	PRUNE_BOARD=$(cat "$2" 2>/dev/null || true)
	case "$PRUNE_BOARD" in
		rg-vita*) PRUNE_KEEP=vita ;;
		rg*) PRUNE_KEEP=rg ;;
		gcs* | mgx* | tui*) PRUNE_KEEP=tui ;;
		rk*) PRUNE_KEEP=rk ;;
		*) return 0 ;;
	esac
	PRUNE_COUNT=0
	for PRUNE_VARIANT in rg rk tui vita; do
		[ "$PRUNE_VARIANT" = "$PRUNE_KEEP" ] && continue
		for PRUNE_MD5 in "$PRUNE_SHARE"/emulator/*/*-"$PRUNE_VARIANT".md5; do
			[ -f "$PRUNE_MD5" ] || continue
			PRUNE_BASE=${PRUNE_MD5%.md5}
			rm -f "$PRUNE_BASE" "$PRUNE_BASE.tar.gz" "$PRUNE_MD5"
			PRUNE_COUNT=$((PRUNE_COUNT + 1))
		done
	done
	[ "$PRUNE_COUNT" -eq 0 ] || printf '\t- Removed %s emulator builds for other platforms, keeping %s\n' "$PRUNE_COUNT" "$PRUNE_KEEP"
}

CLEAR_FREE_SPACE() {
	CLEAR_IMAGE=$1
	printf '\t- Clearing free space in %s\n' "${CLEAR_IMAGE##*/}"
	CLEAR_STATUS=0
	e2fsck -f -y -E discard "$CLEAR_IMAGE" >/dev/null 2>&1 || CLEAR_STATUS=$?
	[ "$CLEAR_STATUS" -le 1 ] || {
		printf "Unable to clear free space in %s (e2fsck status %s)\n" "$CLEAR_IMAGE" "$CLEAR_STATUS" >&2
		return 1
	}
	python3 "$IMAGE_TOOL" journal "$CLEAR_IMAGE" >/dev/null ||
		printf "Warning: the journal in %s was left as it is\n" "${CLEAR_IMAGE##*/}" >&2
}

GET_OFFSET_BYTES() {
	OFFSET_IMAGE=$1
	OFFSET_PARTITION=$2
	OFFSET_BYTES=$(python3 "$IMAGE_TOOL" locate "$OFFSET_IMAGE" "$OFFSET_PARTITION" 2>/dev/null) || return 1
	OFFSET_BYTES=${OFFSET_BYTES%% *}
	case "$OFFSET_BYTES" in ''|*[!0-9]*) return 1 ;; esac
	printf '%s' "$OFFSET_BYTES"
}

CREATE_ARCHIVE() {
	ARCHIVE_NAME=$1
	ARCHIVE_TYPE=$2
	ARCHIVE_SOURCE=$3
	ARCHIVE_TARGET=$4
	[ -d "$ARCHIVE_SOURCE/$ARCHIVE_TYPE" ] || {
		printf "\t- Skipping %s; source is absent\n" "$ARCHIVE_NAME"
		return 0
	}
	mkdir -p "$(dirname "$ARCHIVE_TARGET")"
	rm -f "$ARCHIVE_TARGET"
	printf "\t- Creating %s\n" "$ARCHIVE_NAME"
	(cd "$ARCHIVE_SOURCE" && zip -q -r0 "$ARCHIVE_TARGET" "$ARCHIVE_TYPE")
}

PREPARE_KERNEL_MODULES() {
	for MODULE_DIRECTORY in "$MOUNT_POINT"/lib/modules/*; do
		[ -d "$MODULE_DIRECTORY" ] || continue
		MODULE_VERSION=${MODULE_DIRECTORY##*/}
		# Kernels before 5.2 never shipped modules.builtin.modinfo, so that warning is noise
		DEPMOD_LOG=$(mktemp)
		if ! depmod -b "$MOUNT_POINT" "$MODULE_VERSION" >"$DEPMOD_LOG" 2>&1; then
			cat "$DEPMOD_LOG" >&2
			rm -f "$DEPMOD_LOG"
			return 1
		fi
		grep -v 'modules.builtin.modinfo' "$DEPMOD_LOG" >&2 || true
		rm -f "$DEPMOD_LOG"
		touch "$MODULE_DIRECTORY/depmod.stamp"
	done
}

RSYNC_SOURCE() {
	rsync -a --delete-delay \
		--exclude='.git/' \
		--exclude='.gitmodules' \
		--exclude='LICENSE' \
		--exclude='README.md' \
		--exclude='**/.gitkeep' \
		"$@"
}

LIBPACK_STORE=$INTERNAL_REPO/device/common/pack

LIBPACK_NAME() {
	LIBPACK_NAME_VALUE=${ROOTFS_IMAGE##*/}
	printf '%s' "${LIBPACK_NAME_VALUE%.img}"
}

STAGE_PLATFORM_PACK() {
	PACK_ROOT=$1/device/common/pack
	PACK_PLATFORM=$(LIBPACK_NAME)
	if [ ! -f "$LIBPACK_STORE/$PACK_PLATFORM.sqfs" ] || [ ! -f "$LIBPACK_STORE/$PACK_PLATFORM.manifest" ]; then
		rm -rf "$PACK_ROOT"
		return 0
	fi
	mkdir -p "$PACK_ROOT"
	find "$PACK_ROOT" -mindepth 1 -maxdepth 1 ! -name "$PACK_PLATFORM.sqfs" ! -name "$PACK_PLATFORM.manifest" -exec rm -rf {} +
	for PACK_TYPE in sqfs manifest; do
		cmp -s "$LIBPACK_STORE/$PACK_PLATFORM.$PACK_TYPE" "$PACK_ROOT/$PACK_PLATFORM.$PACK_TYPE" ||
			cp -p "$LIBPACK_STORE/$PACK_PLATFORM.$PACK_TYPE" "$PACK_ROOT/$PACK_PLATFORM.$PACK_TYPE"
	done
}

# The whole of /opt/muos is assembled in a plain folder first, where writing is fast,
# so the image only receives the files that actually changed since the last build
BUILD_OPT_STAGE() {
	OPT_STAGE=$(mktemp -d "$(dirname "$ROOTFS_IMAGE")/.optstage.XXXXXX")
	OPT_ROOT=$OPT_STAGE/muos
	mkdir -p "$OPT_ROOT"

	printf '\t- Assembling MustardOS internals\n'
	for INTERNAL_DIRECTORY in config device frontend kiosk script share update; do
		RSYNC_SOURCE --exclude='device/common/pack/' "$INTERNAL_REPO/$INTERNAL_DIRECTORY" "$OPT_ROOT/"
	done
	PRINT_PROGRESS 1 6 'Assembled MustardOS internals'

	printf '\t- Assembling frontend\n'
	RSYNC_SOURCE "$FRONTEND_REPO/bin/" "$OPT_ROOT/frontend/"
	STAGE_PLATFORM_PACK "$OPT_ROOT"
	PRINT_PROGRESS 2 6 'Assembled frontend'

	INFO_SHARE=$INTERNAL_REPO/share/info
	CREATE_ARCHIVE 'initial user data' init "$INTERNAL_REPO" "$OPT_ROOT/share/archive/muos.init.zip"
	CREATE_ARCHIVE 'RetroArch configuration' config "$INFO_SHARE" "$OPT_ROOT/share/archive/ra.config.zip"
	CREATE_ARCHIVE 'name configuration' name "$INFO_SHARE" "$OPT_ROOT/share/archive/muos.name.zip"

	[ -d "$CORE_DIR" ] || {
		printf '\t- Verified release core cache is absent: %s\n' "$CORE_DIR" >&2
		return 1
	}
	if [ -d "$CORE_DIR" ]; then
		printf '\t- Assembling base cores\n'
		SHARE_POINT=$OPT_ROOT/share
		mkdir -p "$SHARE_POINT/core"
		CORE_SKIPPED=0
		for CORE_ARCHIVE in "$CORE_DIR"/*.muxzip; do
			[ -f "$CORE_ARCHIVE" ] || continue
			CORE_NAME=${CORE_ARCHIVE##*/Core.-.}
			CORE_NAME=${CORE_NAME%.muxzip}
			if [ -r "$CORE_DOWNLOAD_ONLY" ] && grep -qxF "$CORE_NAME" "$CORE_DOWNLOAD_ONLY"; then
				CORE_SKIPPED=$((CORE_SKIPPED + 1))
				continue
			fi
			ARCHIVE_ENTRIES=$(unzip -Z1 "$CORE_ARCHIVE")
			TOP_DIRECTORIES=$(printf '%s\n' "$ARCHIVE_ENTRIES" | cut -d/ -f1 | LC_ALL=C sort -u)
			MATCHED=0
			for TOP_DIRECTORY in $TOP_DIRECTORIES; do
				case "$TOP_DIRECTORY" in
					assign)
						unzip -oq "$CORE_ARCHIVE" 'assign/*' -d "$SHARE_POINT/info"
						MATCHED=1
						;;
					core|emulator)
						unzip -oq "$CORE_ARCHIVE" "$TOP_DIRECTORY/*" -d "$SHARE_POINT"
						MATCHED=1
						;;
				esac
			done
			if [ "$MATCHED" -eq 0 ]; then
				if printf '%s\n' "$ARCHIVE_ENTRIES" | grep -q '\.so$'; then
					unzip -oq "$CORE_ARCHIVE" '*.so' -d "$SHARE_POINT/core"
				else
					printf '\t- No core library in %s\n' "${CORE_ARCHIVE##*/}" >&2
				fi
			fi
		done

		[ "$CORE_SKIPPED" -eq 0 ] || printf '\t- Left out %s download-only cores\n' "$CORE_SKIPPED"

		# Record what was installed so the device can compare itself against a later
		# release instead of having to guess from file dates or sizes.
		CORE_ARCHITECTURE=
		[ ! -r "$CORE_DIR/architecture" ] || CORE_ARCHITECTURE=$(tr -d '\r\n' <"$CORE_DIR/architecture")
		case "$CORE_ARCHITECTURE" in
			aarch64 | armhf | x86_64 | x86 | riscv64) ;;
			*) printf '\t- Core architecture marker is absent or invalid\n' >&2; return 1 ;;
		esac
		CORE_MANIFEST=$CORE_DIR/core-manifest-$CORE_ARCHITECTURE.json
		if [ -f "$CORE_MANIFEST" ]; then
			printf '\t- Assembling core manifest\n'
			mkdir -p "$SHARE_POINT/info/manifest"
			cp -p "$CORE_MANIFEST" "$SHARE_POINT/info/manifest/manifest-$CORE_ARCHITECTURE.json"
			# Keep the historical path for older frontend builds and recovery tools. The
			# architecture-specific copy is authoritative for current builds.
			cp -p "$CORE_MANIFEST" "$SHARE_POINT/info/manifest/manifest.json"
		else
			printf '\t- No %s core manifest to install\n' "$CORE_ARCHITECTURE" >&2
			return 1
		fi

		if [ -f "$CORE_DIR/core-definitions.zip" ]; then
			printf '\t- Assembling core definitions\n'
			mkdir -p "$SHARE_POINT/info/manifest"
			rm -rf "$SHARE_POINT/info/manifest/core"
			unzip -qq -o "$CORE_DIR/core-definitions.zip" 'core/*' -d "$SHARE_POINT/info/manifest"
		else
			printf '\t- No core definitions to install\n' >&2
			return 1
		fi
	fi

	case "${ROOTFS_IMAGE##*/}" in
		h700.img | a133.img) ;;
		*) rm -rf "$OPT_ROOT/share/wasabi/cedar" ;;
	esac
	PRINT_PROGRESS 3 6 'Assembled release data'
}

# A freshly zipped archive differs only by its file date, so an identical one keeps
# the date already in the image and is skipped by the sync
KEEP_UNCHANGED_ARCHIVES() {
	for STAGED_ARCHIVE in "$OPT_ROOT"/share/archive/*.zip; do
		[ -f "$STAGED_ARCHIVE" ] || continue
		IMAGE_ARCHIVE=$MOUNT_POINT/opt/muos/share/archive/${STAGED_ARCHIVE##*/}
		[ -f "$IMAGE_ARCHIVE" ] || continue
		cmp -s "$STAGED_ARCHIVE" "$IMAGE_ARCHIVE" && touch -r "$IMAGE_ARCHIVE" "$STAGED_ARCHIVE"
	done
	return 0
}

PREPARE_ROOTFS() {
	printf "\nPreparing base rootfs: %s\n" "$ROOTFS_IMAGE"
	PRINT_PROGRESS 0 6 'Starting rootfs update'
	BUILD_OPT_STAGE

	MOUNT_IMAGE "$ROOTFS_IMAGE"
	mkdir -p "$MOUNT_POINT/opt/muos"
	KEEP_UNCHANGED_ARCHIVES

	printf '\t- Updating changed files in the rootfs\n'
	rsync -a --delete --inplace --itemize-changes "$OPT_ROOT/" "$MOUNT_POINT/opt/muos/" |
		awk '$1 ~ /^[<>c]/ { changed++ } $1 ~ /^\*deleting/ { deleted++ } END { printf "\t  %d files written, %d removed\n", changed, deleted }'
	rm -rf "$OPT_STAGE"
	OPT_STAGE=
	PRINT_PROGRESS 4 6 'Updated changed files'

	COMMON_ROOTFS_INSTALLER=$MOUNT_POINT/opt/muos/script/system/rootfs.sh
	if [ -f "$COMMON_ROOTFS_INSTALLER" ]; then
		printf '\t- Installing common rootfs configuration\n'
		sh "$COMMON_ROOTFS_INSTALLER" install "$MOUNT_POINT"
	fi

	LIBPACK_LIST=$INTERNAL_REPO/share/conf/libpack.list
	if [ -f "$LIBPACK_LIST" ]; then
		printf '\t- Building compressed library pack\n'
		python3 -I "$SCRIPT_ROOT/libpack.py" "$MOUNT_POINT" "$LIBPACK_LIST" "$LIBPACK_STORE" "$(LIBPACK_NAME)" || {
			printf "Unable to build the library pack for %s\n" "${ROOTFS_IMAGE##*/}" >&2
			return 1
		}
		chown -R "$BUILD_OWNER:$BUILD_GROUP" "$LIBPACK_STORE" 2>/dev/null || true
		STAGE_PLATFORM_PACK "$MOUNT_POINT/opt/muos"
	fi

	case "${ROOTFS_IMAGE##*/}" in
		h700.img | a133.img)
			CEDAR_RUNTIME="$MOUNT_POINT/opt/muos/share/wasabi/cedar"
			if [ -d "$CEDAR_RUNTIME" ]; then
				cp -f "$CEDAR_RUNTIME/etc/cedarx.conf" "$MOUNT_POINT/etc/cedarx.conf"
				cp -f "$CEDAR_RUNTIME/etc/cedarc.conf" "$MOUNT_POINT/etc/cedarc.conf"
			fi
			;;
	esac

	PREPARE_KERNEL_MODULES
	PRINT_PROGRESS 5 6 'Prepared kernel modules'

	NORMALISE_ROOTFS_OWNERSHIP
	UNMOUNT_IMAGE
	CLEAR_FREE_SPACE "$ROOTFS_IMAGE"
	PRINT_PROGRESS 6 6 'Rootfs update complete'
}

RESIZE_STAGE_ROOTFS() {
	RESIZE_IMAGE=$1
	RESIZE_BYTES=$2
	RESIZE_MODE=$3
	RESIZE_CURRENT=$(stat -c '%s' "$RESIZE_IMAGE")
	case "$RESIZE_MODE" in
		grow) [ "$RESIZE_BYTES" -gt "$RESIZE_CURRENT" ] || return 0 ;;
		shrink) [ "$RESIZE_BYTES" -lt "$RESIZE_CURRENT" ] || return 0 ;;
	esac
	e2fsck -fp "$RESIZE_IMAGE" >/dev/null 2>&1 || {
		printf 'The rootfs filesystem failed its check before resizing\n' >&2
		return 1
	}
	[ "$RESIZE_MODE" = shrink ] || truncate -s "$RESIZE_BYTES" "$RESIZE_IMAGE"
	RESIZE_FORCE=
	[ "$RESIZE_MODE" = grow ] || RESIZE_FORCE=-f
	resize2fs $RESIZE_FORCE "$RESIZE_IMAGE" "$((RESIZE_BYTES / 1048576))M" >"$RESIZE_IMAGE.log" 2>&1 || {
		cat "$RESIZE_IMAGE.log" >&2
		rm -f "$RESIZE_IMAGE.log"
		printf 'The rootfs content does not fit in %s MiB, so raise ROOTFS_SIZE in config/settings.conf\n' "$((RESIZE_BYTES / 1048576))" >&2
		return 1
	}
	rm -f "$RESIZE_IMAGE.log"
	[ "$RESIZE_MODE" = grow ] || truncate -s "$RESIZE_BYTES" "$RESIZE_IMAGE"
	e2fsck -fn "$RESIZE_IMAGE" >/dev/null 2>&1 || {
		printf 'The rootfs filesystem is not clean after resizing to %s MiB\n' "$((RESIZE_BYTES / 1048576))" >&2
		return 1
	}
	printf '\t- Resized the rootfs from %s MiB to %s MiB\n' "$((RESIZE_CURRENT / 1048576))" "$((RESIZE_BYTES / 1048576))"
}

CHECK_ROOTFS_FREE() {
	FREE_BYTES=$(dumpe2fs -h "$1" 2>/dev/null | awk -F: '/^Free blocks/{f=$2}/^Block size/{b=$2}END{printf "%d", f*b}')
	[ "$FREE_BYTES" -ge "$(($2 * 1048576))" ] || {
		printf '%s has %s MiB free in its rootfs but ROOTFS_MIN_FREE asks for %s MiB, so raise ROOTFS_SIZE\n' \
			"$IMAGE_NAME" "$((FREE_BYTES / 1048576))" "$2" >&2
		return 1
	}
	printf '\t- Rootfs has %s MiB free\n' "$((FREE_BYTES / 1048576))"
}

SPECIALISE_ROOTFS() {
	OUTPUT_IMAGE=$1
	IMAGE_NAME=${OUTPUT_IMAGE##*/}
	case "$IMAGE_NAME" in
		MustardOS_?*_*.img) DEVICE_NAME=${IMAGE_NAME#MustardOS_}; DEVICE_NAME=${DEVICE_NAME%%_*} ;;
		*) DEVICE_NAME= ;;
	esac
	DEVICE_IMAGE=$BASE_DIR/$(printf '%s' "$DEVICE_NAME" | tr '[:upper:]' '[:lower:]').img
	[ -f "$DEVICE_IMAGE" ] || { printf "Base image not found: %s\n" "$DEVICE_IMAGE" >&2; return 1; }
	[ -n "$DEVICE_NAME" ] || { printf "Unable to identify device image: %s\n" "$IMAGE_NAME" >&2; return 1; }
	DEVICE_PACKAGE=$(printf '%s' "${DEVICE_NAME%%_*}" | tr '[:upper:]' '[:lower:]')
	DEVICE_SOURCE=

	printf "\nSpecialising %s\n" "$IMAGE_NAME"
	ROOTFS_DIRECTORY=$(dirname "$ROOTFS_IMAGE")
	STAGE_DIRECTORY=$(mktemp -d "$ROOTFS_DIRECTORY/stage.XXXXXX")
	STAGE_ROOTFS=$STAGE_DIRECTORY/rootfs.img
	cp --reflink=auto --sparse=always "$ROOTFS_IMAGE" "$STAGE_ROOTFS"
	RESIZE_STAGE_ROOTFS "$STAGE_ROOTFS" "$ROOTFS_SIZE_BYTES" grow

	MOUNT_IMAGE "$STAGE_ROOTFS"
	DEVICE_ROOT=$MOUNT_POINT/opt/muos/device
	DEVICE_SOURCE=$DEVICE_ROOT/$DEVICE_PACKAGE
	DEVICE_COMMON=$DEVICE_ROOT/common
	[ -d "$DEVICE_SOURCE" ] || { printf "Device package is absent from rootfs: %s\n" "$DEVICE_PACKAGE" >&2; return 1; }

	for DEVICE_DIRECTORY in "$DEVICE_ROOT"/*/; do
		[ -d "$DEVICE_DIRECTORY" ] || continue
		[ "${DEVICE_DIRECTORY%/}" = "$DEVICE_SOURCE" ] && continue
		[ "${DEVICE_DIRECTORY%/}" = "$DEVICE_COMMON" ] && continue
		rm -rf "$DEVICE_DIRECTORY"
	done
	# The common layer is source-only. Flatten it first, then apply the selected
	# device so device-specific files take precedence in the production tree.
	if [ -d "$DEVICE_COMMON" ]; then
		cp -a "$DEVICE_COMMON/." "$DEVICE_ROOT/"
	fi
	cp -a "$DEVICE_SOURCE/." "$DEVICE_ROOT/"
	rm -rf "$DEVICE_SOURCE" "$DEVICE_COMMON"
	PRUNE_EMULATORS "$MOUNT_POINT/opt/muos/share" "$DEVICE_ROOT/config/board/name"
	printf '%s' "$BUILD_ID" >"$MOUNT_POINT/opt/muos/config/system/build"
	NORMALISE_ROOTFS_OWNERSHIP

	case "$DEVICE_PACKAGE" in
		rk-g350-v | rk-pixel-2)
			RK_PACKAGE=$MUOS_REPO_ROOT/internal/device/$DEVICE_PACKAGE/package
			RK_BOOT_OFFSET=$(GET_OFFSET_BYTES "$DEVICE_IMAGE" boot) || RK_BOOT_OFFSET=
			case "$RK_BOOT_OFFSET" in
				'' | *[!0-9]*) printf 'Unable to locate FAT boot partition in %s\n' "$IMAGE_NAME" >&2; return 1 ;;
			esac
			RK_BOOT_IMAGE=$DEVICE_IMAGE@@$RK_BOOT_OFFSET
			for RK_BOOT_FILE in "$RK_PACKAGE/Image" "$RK_PACKAGE/boot.ini" "$RK_PACKAGE"/*.dtb; do
				[ -f "$RK_BOOT_FILE" ] || continue
				MTOOLS_SKIP_CHECK=1 mcopy -o -i "$RK_BOOT_IMAGE" "$RK_BOOT_FILE" "::${RK_BOOT_FILE##*/}" || return 1
			done
			printf '\t- Updated the Rockchip FAT boot partition\n'
			;;
	esac

	# The Vita Pro boots the kernel and its second device-tree copy from a FAT
	# partition. Keep those files aligned with the signed device package as part
	# of normal image specialisation rather than relying on a hand-updated image.
	if [ "$DEVICE_PACKAGE" = rg-vita-pro ]; then
		VITA_PACKAGE=$MUOS_REPO_ROOT/internal/device/$DEVICE_PACKAGE/package
		VITA_BOOT_IMAGE=$DEVICE_IMAGE@@29360128
		VITA_KERNEL_DTB=$VITA_PACKAGE/rk3576-anbernic-rg-vita-pro.dtb
		[ -f "$VITA_PACKAGE/Image" ] || { printf 'Vita Pro kernel is absent from the device package\n' >&2; return 1; }
		[ -f "$VITA_KERNEL_DTB" ] || { printf 'Vita Pro kernel device tree is absent from the device package\n' >&2; return 1; }
		[ -f "$VITA_PACKAGE/extlinux.conf" ] || { printf 'Vita Pro extlinux configuration is absent from the device package\n' >&2; return 1; }
		MTOOLS_SKIP_CHECK=1 mcopy -o -i "$VITA_BOOT_IMAGE" "$VITA_PACKAGE/Image" ::boot/Image || return 1
		MTOOLS_SKIP_CHECK=1 mcopy -o -i "$VITA_BOOT_IMAGE" "$VITA_PACKAGE/extlinux.conf" ::extlinux/extlinux.conf || return 1
		MTOOLS_SKIP_CHECK=1 mcopy -o -i "$VITA_BOOT_IMAGE" "$VITA_KERNEL_DTB" \
			::boot/rk3576-anbernic-rg-vita-pro.dtb || return 1
		printf '\t- Updated the Vita Pro FAT boot partition\n'
	fi

	# The Vita Pro needs U-Boot-specific panel sequencing during initial power-up,
	# while Linux uses a separate handoff-safe DTB. Other Rockchip devices retain
	# the historical single-DTB behaviour.
	if [ "$DEVICE_PACKAGE" = rg-vita-pro ]; then
		VITA_RESOURCE_DTB=$VITA_PACKAGE/rk3576-anbernic-rg-vita-pro.resource.dtb
		[ -f "$VITA_RESOURCE_DTB" ] || { printf 'Vita Pro U-Boot device tree is absent from the device package\n' >&2; return 1; }
		python3 "$SCRIPT_ROOT/resource.py" "$DEVICE_IMAGE" "$VITA_RESOURCE_DTB" || return 1
	else
		for PACKAGE_DTB in "$MUOS_REPO_ROOT/internal/device/$DEVICE_PACKAGE/package"/*.dtb; do
			[ -f "$PACKAGE_DTB" ] || continue
			python3 "$SCRIPT_ROOT/resource.py" "$DEVICE_IMAGE" "$PACKAGE_DTB" || return 1
		done
	fi

	PACKAGE_KERNEL=$MUOS_REPO_ROOT/internal/device/$DEVICE_PACKAGE/package/kernel.bin
	if [ -f "$PACKAGE_KERNEL" ]; then
		KERNEL_OFFSET=$(GET_OFFSET_BYTES "$DEVICE_IMAGE" boot) || KERNEL_OFFSET=
		case "$KERNEL_OFFSET" in
			'' | *[!0-9]*) printf 'Unable to locate boot partition in %s\n' "$IMAGE_NAME" >&2; return 1 ;;
		esac
		[ "$(dd if="$DEVICE_IMAGE" bs=1 skip="$KERNEL_OFFSET" count=8 2>/dev/null)" = 'ANDROID!' ] || {
			printf 'Boot partition is not an Android boot image in %s\n' "$IMAGE_NAME" >&2
			return 1
		}
		KERNEL_SIZE=$(stat -c '%s' "$PACKAGE_KERNEL")
		KERNEL_HEADER_SIZE=$(od -A n -t u4 -j $((KERNEL_OFFSET + 8)) -N 4 "$DEVICE_IMAGE" | tr -d ' ')
		KERNEL_PAGE=$(od -A n -t u4 -j $((KERNEL_OFFSET + 36)) -N 4 "$DEVICE_IMAGE" | tr -d ' ')
		[ "$KERNEL_HEADER_SIZE" -eq "$KERNEL_SIZE" ] || {
			printf 'Kernel size %s does not match the boot image kernel size %s in %s\n' \
				"$KERNEL_SIZE" "$KERNEL_HEADER_SIZE" "$IMAGE_NAME" >&2
			return 1
		}
		dd if="$PACKAGE_KERNEL" of="$DEVICE_IMAGE" bs=1M oflag=seek_bytes seek=$((KERNEL_OFFSET + KERNEL_PAGE)) \
			conv=notrunc,fsync 2>/dev/null
		KERNEL_HASH=$(dd if="$DEVICE_IMAGE" bs=1M iflag=skip_bytes,count_bytes skip=$((KERNEL_OFFSET + KERNEL_PAGE)) \
			count="$KERNEL_SIZE" 2>/dev/null | sha256sum)
		[ "${KERNEL_HASH%% *}" = "$(sha256sum "$PACKAGE_KERNEL" | cut -d ' ' -f1)" ] || {
			printf 'Kernel verification failed for %s\n' "$IMAGE_NAME" >&2
			return 1
		}
		printf '\t- Updated and verified the kernel\n'
	fi

	PACKAGE_BOOT=$MUOS_REPO_ROOT/internal/device/$DEVICE_PACKAGE/package/boot_package.fex
	if [ -f "$PACKAGE_BOOT" ]; then
		[ "$(dd if="$PACKAGE_BOOT" bs=1 count=13 2>/dev/null)" = sunxi-package ] || {
			printf 'Invalid boot package for %s\n' "$DEVICE_PACKAGE" >&2
			return 1
		}
		BOOT_PACKAGE_OFFSET=$(dd if="$DEVICE_IMAGE" bs=1M count=64 2>/dev/null |
			grep -aboF sunxi-package | awk -F: '$1 % 512 == 0 { print $1; exit }')
		case "$BOOT_PACKAGE_OFFSET" in
			'' | *[!0-9]*) printf 'Unable to locate boot package in %s\n' "$IMAGE_NAME" >&2; return 1 ;;
		esac
		BOOT_PACKAGE_SIZE=$(stat -c '%s' "$PACKAGE_BOOT")
		[ $((BOOT_PACKAGE_SIZE % 512)) -eq 0 ] || {
			printf 'Boot package is not sector aligned for %s\n' "$DEVICE_PACKAGE" >&2
			return 1
		}
		FIRST_PARTITION_OFFSET=$(GET_OFFSET_BYTES "$DEVICE_IMAGE" 1) || FIRST_PARTITION_OFFSET=
		case "$FIRST_PARTITION_OFFSET" in
			'' | *[!0-9]*) printf 'Unable to locate first partition in %s\n' "$IMAGE_NAME" >&2; return 1 ;;
		esac
		[ $((BOOT_PACKAGE_OFFSET + BOOT_PACKAGE_SIZE)) -le "$FIRST_PARTITION_OFFSET" ] || {
			printf 'Boot package does not fit before the first partition in %s\n' "$IMAGE_NAME" >&2
			return 1
		}
		dd if="$PACKAGE_BOOT" of="$DEVICE_IMAGE" bs=512 seek=$((BOOT_PACKAGE_OFFSET / 512)) \
			conv=notrunc,fsync 2>/dev/null
		BOOT_PACKAGE_HASH=$(dd if="$DEVICE_IMAGE" bs=512 skip=$((BOOT_PACKAGE_OFFSET / 512)) \
			count=$((BOOT_PACKAGE_SIZE / 512)) 2>/dev/null | sha256sum)
		[ "${BOOT_PACKAGE_HASH%% *}" = "$(sha256sum "$PACKAGE_BOOT" | cut -d ' ' -f1)" ] || {
			printf 'Boot package verification failed for %s\n' "$IMAGE_NAME" >&2
			return 1
		}
		printf '\t- Updated and verified the boot package\n'
	fi

	HEAD_CLEARED=$(python3 "$IMAGE_TOOL" clean "$DEVICE_IMAGE") || {
		printf 'Unable to clear free space in the head of %s\n' "$IMAGE_NAME" >&2
		return 1
	}
	[ "$HEAD_CLEARED" -eq 0 ] || printf '\t- Cleared %s bytes of unused space in the head\n' "$HEAD_CLEARED"

	MUOS_TREE_CACHE=$TREE_CACHE \
	MUOS_REPO_ROOT=$MUOS_REPO_ROOT \
	MUOS_RELEASE_KEYS=$MUOS_RELEASE_KEYS \
	MUOS_SIGNING_KEY=$MUOS_SIGNING_KEY \
	MUOS_PUBLIC_KEY=$MUOS_PUBLIC_KEY \
		"$STAMP_SCRIPT" "$DEVICE_IMAGE" "$MOUNT_POINT" "$DEVICE_PACKAGE"

	NORMALISE_ROOTFS_OWNERSHIP
	UNMOUNT_IMAGE
	RESIZE_STAGE_ROOTFS "$STAGE_ROOTFS" "$ROOTFS_SIZE_BYTES" shrink
	CHECK_ROOTFS_FREE "$STAGE_ROOTFS" "$ROOTFS_MIN_FREE_MIB"
	CLEAR_FREE_SPACE "$STAGE_ROOTFS"
	HEAD_MOVED=$(python3 "$IMAGE_TOOL" resize "$DEVICE_IMAGE" "$ROOTFS_SIZE_BYTES") || {
		printf 'Unable to set the rootfs partition size in %s\n' "$IMAGE_NAME" >&2
		return 1
	}
	[ "$HEAD_MOVED" -eq 0 ] || printf '\t- Set the rootfs partition to %s MiB\n' "$((ROOTFS_SIZE_BYTES / 1048576))"
	ROOTFS_LAYOUT=$(python3 "$IMAGE_TOOL" locate "$DEVICE_IMAGE" "$ROOTFS_PARTITION") || {
		printf "Unable to locate partition %s in %s\n" "$ROOTFS_PARTITION" "$IMAGE_NAME" >&2
		return 1
	}
	[ "$ROOTFS_LAYOUT" = "$(python3 "$IMAGE_TOOL" locate "$DEVICE_IMAGE" rootfs)" ] || {
		printf "Partition %s is not the rootfs partition in %s\n" "$ROOTFS_PARTITION" "$IMAGE_NAME" >&2
		return 1
	}
	[ "$(stat -c '%s' "$DEVICE_IMAGE")" -eq "${ROOTFS_LAYOUT%% *}" ] || {
		printf "Device image %s must end where the rootfs partition starts\n" "$IMAGE_NAME" >&2
		return 1
	}
	[ "$(stat -c '%s' "$STAGE_ROOTFS")" -eq "${ROOTFS_LAYOUT##* }" ] || {
		printf "Rootfs image does not match the rootfs partition size in %s\n" "$IMAGE_NAME" >&2
		return 1
	}
	mkdir -p "$(dirname "$OUTPUT_IMAGE")"
	python3 "$IMAGE_TOOL" assemble "$DEVICE_IMAGE" "$STAGE_ROOTFS" "$USERDATA_IMAGE" "$OUTPUT_IMAGE" >/dev/null || {
		printf "Unable to assemble %s\n" "$OUTPUT_IMAGE" >&2
		return 1
	}
	chown "$BUILD_OWNER:$BUILD_GROUP" "$OUTPUT_IMAGE" 2>/dev/null || true
	printf '\t- Assembled %s\n' "$OUTPUT_IMAGE"
	for STALE_IMAGE in "$(dirname "$OUTPUT_IMAGE")/MustardOS_${DEVICE_NAME}_"*.img; do
		[ -f "$STALE_IMAGE" ] && [ "$STALE_IMAGE" != "$OUTPUT_IMAGE" ] || continue
		rm -f "$STALE_IMAGE"
		printf '\t- Removed the older image %s\n' "${STALE_IMAGE##*/}"
	done
	"$SH_COMMAND" "$SCRIPT_ROOT/verify.sh" "$OUTPUT_IMAGE" "$ROOTFS_PARTITION"
	rm -rf "$STAGE_DIRECTORY"
	STAGE_DIRECTORY=
}

ROOTFS_PREPARE_ONLY=${ROOTFS_PREPARE_ONLY:-0}
ROOTFS_SKIP_PREPARE=${ROOTFS_SKIP_PREPARE:-0}
case "$ROOTFS_PREPARE_ONLY:$ROOTFS_SKIP_PREPARE" in
	0:0 | 0:1 | 1:0) ;;
	*) printf 'Invalid rootfs preparation mode\n' >&2; exit 1 ;;
esac
if [ "$ROOTFS_PREPARE_ONLY" -eq 1 ]; then
	[ "$#" -eq 2 ] || {
		printf "Usage: ROOTFS_PREPARE_ONLY=1 %s ROOTFS_IMAGE ROOTFS_PARTITION\n" "$0" >&2
		exit 1
	}
else
	[ "$#" -ge 3 ] || {
		printf "Usage: %s ROOTFS_IMAGE ROOTFS_PARTITION DEVICE_IMAGE...\n" "$0" >&2
		exit 1
	}
fi

ROOTFS_IMAGE=$1
ROOTFS_PARTITION=$2
shift 2

LOAD_SETTINGS
ROOTFS_PLATFORM=${ROOTFS_IMAGE##*/}
ROOTFS_PLATFORM=${ROOTFS_PLATFORM%.img}
ROOTFS_SIZE_BYTES=$(($(PLATFORM_SETTING ROOTFS_SIZE "$ROOTFS_PLATFORM") * 1048576))
ROOTFS_MIN_FREE_MIB=$(PLATFORM_SETTING ROOTFS_MIN_FREE "$ROOTFS_PLATFORM")

REQUIRE_CMDS awk chgrp chown cmp cp cut debugfs depmod dumpe2fs e2fsck find git grep mcopy mksquashfs mount openssl python3 resize2fs rsync sed sha256sum sort stat strings touch tr truncate umount unzip xxhsum zip
[ -x "$STAMP_SCRIPT" ] || { printf "Stamp worker is not executable: %s\n" "$STAMP_SCRIPT" >&2; exit 1; }
[ -x "$IMAGE_TOOL" ] || { printf "Image tool is not executable: %s\n" "$IMAGE_TOOL" >&2; exit 1; }
[ -x "$SCRIPT_ROOT/verify.sh" ] || { printf "Image verifier is not executable: %s\n" "$SCRIPT_ROOT/verify.sh" >&2; exit 1; }
[ -f "$ROOTFS_IMAGE" ] || { printf "Rootfs image not found: %s\n" "$ROOTFS_IMAGE" >&2; exit 1; }
case "$ROOTFS_PARTITION" in ''|*[!0-9]*) printf "Invalid rootfs partition: %s\n" "$ROOTFS_PARTITION" >&2; exit 1 ;; esac
if [ "$ROOTFS_PREPARE_ONLY" -eq 0 ]; then
	for DEVICE_IMAGE in "$@"; do
		BASE_CHECK=${DEVICE_IMAGE##*/MustardOS_}
		BASE_CHECK=$BASE_DIR/$(printf '%s' "${BASE_CHECK%%_*}" | tr '[:upper:]' '[:lower:]').img
		[ -f "$BASE_CHECK" ] || { printf "Base image not found: %s\n" "$BASE_CHECK" >&2; exit 1; }
	done
	[ -f "$USERDATA_IMAGE" ] || { printf "Userdata image not found: %s\n" "$USERDATA_IMAGE" >&2; exit 1; }
fi
[ -f "$MUOS_SIGNING_KEY" ] || { printf "Signing key not found: %s\n" "$MUOS_SIGNING_KEY" >&2; exit 1; }
[ -f "$MUOS_PUBLIC_KEY" ] || { printf "Public key not found: %s\n" "$MUOS_PUBLIC_KEY" >&2; exit 1; }

BUILD_ID=$(git -c safe.directory="$INTERNAL_REPO" -C "$INTERNAL_REPO" rev-parse --short HEAD)
[ -n "$BUILD_ID" ] || { printf 'Unable to determine build ID\n' >&2; exit 1; }
TREE_CACHE=$(mktemp)
trap CLEAN_UP EXIT HUP INT TERM
PREPARE_MEMORY

if [ "$ROOTFS_SKIP_PREPARE" -eq 0 ]; then
	PREPARE_ROOTFS
fi
if [ "$ROOTFS_PREPARE_ONLY" -eq 1 ]; then
	printf '\nRootfs preparation complete: %s\n' "$ROOTFS_IMAGE"
	exit 0
fi
IMAGE_TOTAL=$#
IMAGE_CURRENT=0
PRINT_PROGRESS 0 "$IMAGE_TOTAL" 'Starting selected device images'
for DEVICE_IMAGE in "$@"; do
	SPECIALISE_ROOTFS "$DEVICE_IMAGE"
	IMAGE_CURRENT=$((IMAGE_CURRENT + 1))
	PRINT_PROGRESS "$IMAGE_CURRENT" "$IMAGE_TOTAL" "${DEVICE_IMAGE##*/} complete"
	CLEAR_MEMORY
done

printf '%s\n' "$BUILD_ID" >"$BUILD_ID_FILE"
chmod 0600 "$BUILD_ID_FILE"
RUN_ROOT chown "$BUILD_OWNER:$BUILD_GROUP" "$BUILD_ID_FILE"
printf '\nRootfs build complete: %s\n' "$BUILD_ID"
