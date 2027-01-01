#!/bin/sh

. "${SCRIPT_ROOT:-$(CDPATH='' cd "$(dirname "$0")" && pwd)}/device.sh"

PRUNE_EMULATORS() {
	PRUNE_SHARE=$1
	PRUNE_KEEP=$(EMULATOR_VARIANT "$2")
	[ -n "$PRUNE_KEEP" ] || return 0
	PRUNE_COUNT=0
	for PRUNE_VARIANT in $(EMULATOR_VARIANTS); do
		[ "$PRUNE_VARIANT" = "$PRUNE_KEEP" ] && continue
		for PRUNE_MD5 in "$PRUNE_SHARE"/emulator/*/*-"$PRUNE_VARIANT".md5; do
			[ -f "$PRUNE_MD5" ] || continue
			PRUNE_BASE=${PRUNE_MD5%.md5}
			rm -f "$PRUNE_BASE" "$PRUNE_BASE.tar" "$PRUNE_MD5"
			PRUNE_COUNT=$((PRUNE_COUNT + 1))
		done
	done
	[ "$PRUNE_COUNT" -eq 0 ] || printf '\t- Removed %s emulator builds for other platforms, keeping %s\n' "$PRUNE_COUNT" "$PRUNE_KEEP"
}

FILL_USER_DATA() {
	[ -d "$1/init" ] || return 0
	mkdir -p "$2" "$3/share/archive"
	cp -a --reflink=auto "$1/init" "$2/init"
	python3 -I "$ROUX_ROOT/lib/image/userdata.py" fill "$2/init" "$3" "${ROUX_OUT_ROOT:-${MUOS_ROUX_OUT%/*}}"
	[ -z "${ROUX_IMAGE_COOKBOOK:-}" ] ||
		python3 -I "$ROUX_ROOT/lib/build/cookbook.py" "${ROUX_RECIPE_CACHE:-}" init "$ROUX_IMAGE_COOKBOOK" "$2/init" "$ROOTFS_PLATFORM"
}

STAGE_USER_DATA() {
	[ -d "$1/init" ] || return 0
	FILL_USER_DATA "$@"
	python3 -I "$ROUX_ROOT/lib/image/userdata.py" share "$2/init" "$3" "$3/share/archive/muos.init.list"
}

SHARE_USER_DATA() {
	SHARED_ARCHIVE=$2/share/archive
	SHARED_STORE=$ROUX_WORKSPACE/shared/userdata
	mkdir -p "$SHARED_STORE" "$SHARED_ARCHIVE"
	SHARED_DATA=$SHARED_STORE/$(python3 -I "$ROUX_ROOT/lib/image/userdata.py" key "$1/init" "$2")
	exec 8>>"$SHARED_STORE.lock"
	flock 8
	if [ -d "$SHARED_DATA" ]; then
		cp -p --reflink=auto "$SHARED_DATA/muos.init.list" "$SHARED_DATA/muos.init.zip" "$SHARED_ARCHIVE/"
		touch "$SHARED_DATA"
		printf '\t- Used the initial user data another platform already made\n'
	else
		python3 -I "$ROUX_ROOT/lib/image/userdata.py" share "$1/init" "$2" "$SHARED_ARCHIVE/muos.init.list"
		CREATE_ARCHIVE 'initial user data' init "$1" "$SHARED_ARCHIVE/muos.init.zip"
		rm -rf "$SHARED_STORE/.new"
		mkdir "$SHARED_STORE/.new"
		cp -p --reflink=auto "$SHARED_ARCHIVE/muos.init.list" "$SHARED_ARCHIVE/muos.init.zip" "$SHARED_STORE/.new/"
		sync "$SHARED_STORE/.new/muos.init.list" "$SHARED_STORE/.new/muos.init.zip"
		mv -T "$SHARED_STORE/.new" "$SHARED_DATA"
	fi
	exec 8>&-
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

PREPARE_SYSTEM() {
	PREPARE_OPT=$MOUNT_POINT/opt/muos
	PRUNE_EMULATORS "$PREPARE_OPT/share" "$ROOTFS_PLATFORM"
	if [ -n "${ROUX_IMAGE_LIB32:-}" ]; then
		install -m 644 "$ROUX_IMAGE_LIB32" "$PREPARE_OPT/share/lib32.sqfs"
		mkdir -p "$MOUNT_POINT/lib" "$MOUNT_POINT/usr/lib32"
		ln -sfn /usr/lib32/ld-linux-armhf.so.3 "$MOUNT_POINT/lib/ld-linux-armhf.so.3"
		printf '\t- Added the 32-bit library pack\n'
	fi
	for PREPARE_FOLDER in boot mmc sdcard usb; do mkdir -p "$MOUNT_POINT/mnt/$PREPARE_FOLDER"; done
	sh "$PREPARE_OPT/script/system/rootfs.sh" install "$MOUNT_POINT"
	if [ -d "$INTERNAL_REPO/init" ] && [ "${ROUX_SHARE_SYSTEM:-yes}" = yes ]; then
		FILL_USER_DATA "$INTERNAL_REPO" "$1" "$PREPARE_OPT"
		SHARE_USER_DATA "$1" "$PREPARE_OPT"
	else
		STAGE_USER_DATA "$INTERNAL_REPO" "$1" "$PREPARE_OPT"
		CREATE_ARCHIVE 'initial user data' init "$1" "$PREPARE_OPT/share/archive/muos.init.zip"
	fi
	CREATE_ARCHIVE 'RetroArch configuration' config "$PREPARE_OPT/share/info" "$PREPARE_OPT/share/archive/ra.config.zip"
	CREATE_ARCHIVE 'name configuration' name "$PREPARE_OPT/share/info" "$PREPARE_OPT/share/archive/muos.name.zip"
	if [ "${ROUX_IMAGE_LIBPACK:-yes}" != no ] && [ -f "$INTERNAL_REPO/share/conf/libpack.list" ]; then
		printf '\t- Building compressed library pack\n'
		python3 -I "$SCRIPT_ROOT/libpack.py" "$MOUNT_POINT" "$INTERNAL_REPO/share/conf/libpack.list" "$LIBPACK_STORE" "$(LIBPACK_NAME)" \
			$(PLATFORM_PACK_OPTIONS "$DEVICE_CONF_ROOT" "$(LIBPACK_NAME)")
	fi
	if [ "$(PLATFORM_VALUE "$DEVICE_CONF_ROOT" "$ROOTFS_PLATFORM" PLATFORM_CEDAR)" = yes ]; then
		if [ -d "$PREPARE_OPT/share/wasabi/cedar" ]; then
			cp -f "$PREPARE_OPT/share/wasabi/cedar/etc/cedarx.conf" "$MOUNT_POINT/etc/cedarx.conf"
			cp -f "$PREPARE_OPT/share/wasabi/cedar/etc/cedarc.conf" "$MOUNT_POINT/etc/cedarc.conf"
		fi
	else
		rm -rf "$PREPARE_OPT/share/wasabi/cedar"
	fi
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

USE_DEVICE_DEFAULT() {
	DEVICE_DEFAULT=$(cat "$DEVICE_ROOT/config/$1" 2>/dev/null) || DEVICE_DEFAULT=
	[ -z "$DEVICE_DEFAULT" ] || printf '%s' "$DEVICE_DEFAULT" >"$MOUNT_POINT/opt/muos/config/$2"
}

INSTALL_DEVICE_TREE() {
	DEVICE_ROOT=$MOUNT_POINT/opt/muos/device
	DEVICE_KEPT_PACK=$MOUNT_POINT/opt/muos/.device-pack
	rm -rf "$DEVICE_KEPT_PACK"
	[ ! -d "$DEVICE_ROOT/pack" ] || mv "$DEVICE_ROOT/pack" "$DEVICE_KEPT_PACK"
	python3 -I "$DEVICE_CONF_ROOT/lib/device/devicetree.py" install "$DEVICE_CONF_ROOT" "$MUOS_REPO_ROOT/internal" "$DEVICE_PACKAGE" "$DEVICE_ROOT" || return 1
	[ ! -d "$DEVICE_KEPT_PACK" ] || mv "$DEVICE_KEPT_PACK" "$DEVICE_ROOT/pack"
	USE_DEVICE_DEFAULT swap/zram_size settings/advanced/zramfile
	USE_DEVICE_DEFAULT screen/video_wallpaper visual/video_wallpaper
	PRUNE_EMULATORS "$MOUNT_POINT/opt/muos/share" "$(PLATFORM_OF "$(cat "$DEVICE_ROOT/config/board/name" 2>/dev/null)")"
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
	PACK_ROOT=$1/device/pack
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

UPDATE_DEVICE_HEAD() {
	DEVICE_LOAD "$DEVICE_PACKAGE"
	HEAD_PACKAGE=${DEVICE_PACKAGE_DIR:-$DEVICE_CONF_ROOT/device/$DEVICE_PACKAGE/files/package}
	if [ -n "$DEVICE_BOOT_FILES" ]; then
		HEAD_OFFSET=$(GET_OFFSET_BYTES "$DEVICE_IMAGE" "$DEVICE_BOOT_PARTITION") || HEAD_OFFSET=
		case "$HEAD_OFFSET" in
			'' | *[!0-9]*) printf 'Error: unable to locate the FAT %s partition in %s\n' "$DEVICE_BOOT_PARTITION" "$IMAGE_NAME" >&2; return 1 ;;
		esac
		HEAD_IMAGE=$DEVICE_IMAGE@@$HEAD_OFFSET
		HEAD_ENTRIES=$(printf '%s\n' "$DEVICE_BOOT_FILES" | tr ' ' '\n')
		while IFS= read -r HEAD_ENTRY; do
			[ -n "$HEAD_ENTRY" ] || continue
			HEAD_NAME=${HEAD_ENTRY%%:*}
			HEAD_DEST=
			case "$HEAD_ENTRY" in *:*) HEAD_DEST=${HEAD_ENTRY#*:} ;; esac
			HEAD_FOUND=0
			for HEAD_FILE in "$HEAD_PACKAGE"/$HEAD_NAME; do
				[ -f "$HEAD_FILE" ] || continue
				HEAD_FOUND=1
				MTOOLS_SKIP_CHECK=1 mcopy -o -i "$HEAD_IMAGE" "$HEAD_FILE" "::${HEAD_DEST:-${HEAD_FILE##*/}}" || return 1
			done
			[ "$HEAD_FOUND" -eq 1 ] || [ "$DEVICE_BOOT_REQUIRED" != yes ] || {
				printf 'Error: %s is absent from the %s device package\n' "$HEAD_NAME" "$DEVICE_PACKAGE" >&2
				return 1
			}
		done <<HEAD_LIST
$HEAD_ENTRIES
HEAD_LIST
		printf '\t- Updated the FAT %s partition\n' "$DEVICE_BOOT_PARTITION"
	fi

	if [ -n "$DEVICE_BOOT_LOGO" ]; then
		LOGO_OFFSET=$(GET_OFFSET_BYTES "$DEVICE_IMAGE" "$DEVICE_BOOT_PARTITION") || LOGO_OFFSET=
		case "$LOGO_OFFSET" in
			'' | *[!0-9]*) printf 'Error: unable to locate the FAT %s partition in %s\n' "$DEVICE_BOOT_PARTITION" "$IMAGE_NAME" >&2; return 1 ;;
		esac
		LOGO_DIR=$(mktemp -d "$TMPDIR/roux-bootlogo.XXXXXX") || return 1
		python3 "$SCRIPT_ROOT/bootlogo.py" "$MOUNT_POINT" "$LOGO_DIR" "$DEVICE_BOOT_LOGO" $DEVICE_BOOT_CHARGE >/dev/null || { rm -rf "$LOGO_DIR"; return 1; }
		for LOGO_FILE in $DEVICE_BOOT_LOGO $DEVICE_BOOT_CHARGE; do
			case "$LOGO_FILE" in
				*/*) MTOOLS_SKIP_CHECK=1 mmd -D s -i "$DEVICE_IMAGE@@$LOGO_OFFSET" "::/${LOGO_FILE%/*}" 2>/dev/null || : ;;
			esac
			MTOOLS_SKIP_CHECK=1 mcopy -o -i "$DEVICE_IMAGE@@$LOGO_OFFSET" "$LOGO_DIR/$LOGO_FILE" "::/$LOGO_FILE" || { rm -rf "$LOGO_DIR"; return 1; }
		done
		rm -rf "$LOGO_DIR"
		printf '\t- Drew the boot logo from the image theme into the FAT %s partition\n' "$DEVICE_BOOT_PARTITION"
	fi

	for PACKAGE_DTB in ${DEVICE_RESOURCE_DTB:+"$HEAD_PACKAGE"/$DEVICE_RESOURCE_DTB}; do
		if [ ! -f "$PACKAGE_DTB" ]; then
			case "$DEVICE_RESOURCE_DTB" in
				*'*'*) continue ;;
				*) printf 'Error: %s is absent from the %s device package\n' "$DEVICE_RESOURCE_DTB" "$DEVICE_PACKAGE" >&2; return 1 ;;
			esac
		fi
		python3 "$SCRIPT_ROOT/rkresource.py" "$DEVICE_IMAGE" "$PACKAGE_DTB" || return 1
	done

	PACKAGE_KERNEL=${DEVICE_PACKAGE_DIR:-$DEVICE_CONF_ROOT/device/$DEVICE_PACKAGE/files/package}/kernel.bin
	if [ -f "$PACKAGE_KERNEL" ]; then
		KERNEL_OFFSET=$(GET_OFFSET_BYTES "$DEVICE_IMAGE" boot) || KERNEL_OFFSET=
		case "$KERNEL_OFFSET" in
			'' | *[!0-9]*) printf 'Error: unable to locate boot partition in %s\n' "$IMAGE_NAME" >&2; return 1 ;;
		esac
		[ "$(dd if="$DEVICE_IMAGE" bs=1 skip="$KERNEL_OFFSET" count=8 2>/dev/null)" = 'ANDROID!' ] || {
			printf 'Error: boot partition is not an Android boot image in %s\n' "$IMAGE_NAME" >&2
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
			printf 'Error: kernel verification failed for %s\n' "$IMAGE_NAME" >&2
			return 1
		}
		printf '\t- Updated and verified the kernel\n'
	fi

	PACKAGE_BOOT=$DEVICE_CONF_ROOT/device/$DEVICE_PACKAGE/files/package/boot_package.fex
	if [ -f "$PACKAGE_BOOT" ]; then
		[ "$(dd if="$PACKAGE_BOOT" bs=1 count=13 2>/dev/null)" = sunxi-package ] || {
			printf 'Error: invalid boot package for %s\n' "$DEVICE_PACKAGE" >&2
			return 1
		}
		BOOT_PACKAGE_OFFSET=$(dd if="$DEVICE_IMAGE" bs=1M count=64 2>/dev/null |
			grep -aboF sunxi-package | awk -F: '$1 % 512 == 0 { print $1; exit }')
		case "$BOOT_PACKAGE_OFFSET" in
			'' | *[!0-9]*) printf 'Error: unable to locate boot package in %s\n' "$IMAGE_NAME" >&2; return 1 ;;
		esac
		BOOT_PACKAGE_SIZE=$(stat -c '%s' "$PACKAGE_BOOT")
		[ $((BOOT_PACKAGE_SIZE % 512)) -eq 0 ] || {
			printf 'Error: boot package is not sector aligned for %s\n' "$DEVICE_PACKAGE" >&2
			return 1
		}
		FIRST_PARTITION_OFFSET=$(GET_OFFSET_BYTES "$DEVICE_IMAGE" 1) || FIRST_PARTITION_OFFSET=
		case "$FIRST_PARTITION_OFFSET" in
			'' | *[!0-9]*) printf 'Error: unable to locate first partition in %s\n' "$IMAGE_NAME" >&2; return 1 ;;
		esac
		[ $((BOOT_PACKAGE_OFFSET + BOOT_PACKAGE_SIZE)) -le "$FIRST_PARTITION_OFFSET" ] || {
			printf 'Error: boot package does not fit before the first partition in %s\n' "$IMAGE_NAME" >&2
			return 1
		}
		dd if="$PACKAGE_BOOT" of="$DEVICE_IMAGE" bs=512 seek=$((BOOT_PACKAGE_OFFSET / 512)) \
			conv=notrunc,fsync 2>/dev/null
		BOOT_PACKAGE_HASH=$(dd if="$DEVICE_IMAGE" bs=512 skip=$((BOOT_PACKAGE_OFFSET / 512)) \
			count=$((BOOT_PACKAGE_SIZE / 512)) 2>/dev/null | sha256sum)
		[ "${BOOT_PACKAGE_HASH%% *}" = "$(sha256sum "$PACKAGE_BOOT" | cut -d ' ' -f1)" ] || {
			printf 'Error: boot package verification failed for %s\n' "$IMAGE_NAME" >&2
			return 1
		}
		printf '\t- Updated and verified the boot package\n'
	fi

	HEAD_CLEARED=$(python3 "$IMAGE_TOOL" clean "$DEVICE_IMAGE") || {
		printf 'Error: unable to clear free space in the head of %s\n' "$IMAGE_NAME" >&2
		return 1
	}
	[ "$HEAD_CLEARED" -eq 0 ] || printf '\t- Cleared %s bytes of unused space in the head\n' "$HEAD_CLEARED"
}
