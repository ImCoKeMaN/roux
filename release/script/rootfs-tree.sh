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
