#!/bin/sh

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

CHECK_ROOTFS_FREE() {
	FREE_BYTES=$(dumpe2fs -h "$1" 2>/dev/null | awk -F: '/^Free blocks/{f=$2}/^Block size/{b=$2}END{printf "%.0f", f*b}')
	[ "$FREE_BYTES" -ge "$(($2 * 1048576))" ] || {
		printf '%s has %s MiB free in its rootfs but ROOTFS_MIN_FREE asks for %s MiB, so raise ROOTFS_SIZE\n' \
			"$IMAGE_NAME" "$((FREE_BYTES / 1048576))" "$2" >&2
		return 1
	}
	printf '\t- Rootfs has %s MiB free\n' "$((FREE_BYTES / 1048576))"
}

INSTALL_DEVICE_TREE() {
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
}

GET_OFFSET_BYTES() {
	OFFSET_IMAGE=$1
	OFFSET_PARTITION=$2
	OFFSET_BYTES=$(python3 "$IMAGE_TOOL" locate "$OFFSET_IMAGE" "$OFFSET_PARTITION" 2>/dev/null) || return 1
	OFFSET_BYTES=${OFFSET_BYTES%% *}
	case "$OFFSET_BYTES" in ''|*[!0-9]*) return 1 ;; esac
	printf '%s' "$OFFSET_BYTES"
}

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

INSTALL_CORES() {
	CORE_OPT_ROOT=$1
	[ -d "$CORE_DIR" ] || {
		printf '\t- Verified release core cache is absent: %s\n' "$CORE_DIR" >&2
		return 1
	}
	if [ -d "$CORE_DIR" ]; then
		printf '\t- Assembling base cores\n'
		SHARE_POINT=$CORE_OPT_ROOT/share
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
}

UPDATE_DEVICE_HEAD() {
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
}
