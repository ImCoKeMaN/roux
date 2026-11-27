#!/bin/sh

. /opt/muos/script/var/func.sh
. /opt/muos/script/var/manifest.sh

BOARD="$(GET_VAR device board/name)"

rm -f /opt/muos/config/settings/advanced/retrofree
rm -f /opt/muos/share/theme/MustardOS/glyph/muxtweakadv/retrofree.svg
rm -f "/opt/muos/share/theme/No Frills/glyph/muxtweakadv/retrofree.svg"
rm -f /opt/muos/script/mux/track.sh
rm -f /opt/muos/script/mux/idle.sh /opt/muos/script/system/lowpower.sh /opt/muos/config/system/idle_inhibit
rm -f /opt/muos/device/config/board/rtc_wake /opt/muos/device/config/board/rtc_clock /opt/muos/device/config/board/event
rm -f /opt/muos/device/config/audio/channel /opt/muos/device/config/audio/ob_internal /opt/muos/device/config/audio/ob_external /opt/muos/device/config/audio/volume /opt/muos/device/config/network/state
rm -f /opt/muos/bin/syncthing /opt/muos/bin/syncthing.backup /opt/muos/script/archive/syncthing.sh /opt/muos/bin/rclone
rm -f /opt/muos/config/web/syncthing /opt/muos/config/web/syncthing_port /opt/muos/config/backup/syncthing
rm -f /opt/muos/share/theme/MustardOS/glyph/muxbackup/syncthing.svg /opt/muos/share/theme/MustardOS/glyph/muxstorage/syncthing.svg /opt/muos/share/theme/MustardOS/glyph/muxwebserv/syncthing.svg
rm -rf /opt/muos/config/syncthing "/opt/muos/share/task/Syncthing Tasks"
rm -rf /opt/muos/share/emulator/scummvm/Extra/fonts/fonts-cjk /opt/muos/share/emulator/scummvm/Extra/fonts/fonts-imgui
find /opt/muos/share/emulator/scummvm/Extra/fonts/fonts -maxdepth 1 -type f -delete 2>/dev/null
rm -f /opt/muos/script/system/user_init.sh /opt/muos/config/backup/init
for HOOK_MOUNT in "$(GET_VAR device storage/rom/mount)" "$(GET_VAR device storage/sdcard/mount)"; do
	[ -d "$HOOK_MOUNT/MUOS" ] || continue
	if [ -d "$HOOK_MOUNT/MUOS/init" ]; then
		mkdir -p "$HOOK_MOUNT/MUOS/hook/startup"
		find "$HOOK_MOUNT/MUOS/init" -mindepth 1 -maxdepth 1 -exec mv -f {} "$HOOK_MOUNT/MUOS/hook/startup/" \;
		rmdir "$HOOK_MOUNT/MUOS/init" 2>/dev/null
	fi
done
for HOOK_EVENT in awake content_finish content_start network_connect network_disconnect shutdown sleep startup; do
	mkdir -p "$(GET_VAR device storage/rom/mount)/MUOS/hook/$HOOK_EVENT"
done
SOUNDFONT_KEEP="$(GET_VAR config settings/general/soundfont)"
SOUNDFONT_USER="$(GET_VAR device storage/rom/mount)/MUOS/soundfont"
for SOUNDFONT in "8MB GM SFX" "JNS-GM 2" "Weeds GM3"; do
	[ -f "/opt/muos/share/soundfont/$SOUNDFONT.sf2" ] || continue
	if [ "$SOUNDFONT" = "$SOUNDFONT_KEEP" ] && mkdir -p "$SOUNDFONT_USER"; then
		mv -f "/opt/muos/share/soundfont/$SOUNDFONT.sf2" "$SOUNDFONT_USER/" && continue
	fi
	rm -f "/opt/muos/share/soundfont/$SOUNDFONT.sf2"
done
if [ -f /opt/muos/share/runtime/love/love ]; then
	rm -rf "/opt/muos/share/application/2048 Plus/.game/bin" "/opt/muos/share/application/muSudoku/.game/bin"
fi
for THEME_IMAGE in /opt/muos/share/theme/MustardOS/*/image; do
	for THEME_VIDEO in "$THEME_IMAGE/screensaver.mp4" "$THEME_IMAGE/wall/muxinstall.mp4"; do
		cmp -s "$THEME_VIDEO" "$THEME_IMAGE/wall/muxlaunch.mp4" && rm -f "$THEME_VIDEO"
	done
done

DEV_SPEC="/opt/device"
NEW_PACKAGE="${DEV_SPEC}/${BOARD}/package"
CUR_PACKAGE="/opt/muos/device/package"
BOOT_OFFSET=16793600

READ_IMAGE() {
	dd if="$1" bs=512 skip=$(($2 / 512)) count=$((($3 + 511) / 512)) 2>/dev/null | head -c "$3"
}

WRITE_IMAGE() {
	dd if="$1" of="$2" bs=512 seek=$(($3 / 512)) conv=notrunc,fsync 2>/dev/null || return 1
	sync
	echo 3 >/proc/sys/vm/drop_caches
	READ_IMAGE "$2" "$3" "$(wc -c <"$1")" | cmp -s - "$1"
}

FLASH_IMAGE() {
	IMAGE_PREVIOUS="$PACKAGE_STAGE/${4% *}.previous"

	READ_IMAGE "$2" "$3" "$(wc -c <"$1")" >"$IMAGE_PREVIOUS" || return 1
	if cmp -s "$IMAGE_PREVIOUS" "$1"; then
		echo "$4 Already Current"
		return 0
	fi

	echo "Updating $4"
	WRITE_IMAGE "$1" "$2" "$3" && return 0

	echo "$4 Write Failed, Restoring Previous $4"
	WRITE_IMAGE "$IMAGE_PREVIOUS" "$2" "$3" && return 1
	return 2
}

FLASH_BOOT_PACKAGE() {
	BOOT_DEVICE="/dev/$(GET_VAR device storage/root/dev)"

	[ -b "$BOOT_DEVICE" ] || return 1
	[ $(($(wc -c <"$1") % 512)) -eq 0 ] || return 1
	[ "$(head -c 13 "$1")" = "sunxi-package" ] || return 1
	[ "$(dd if="$BOOT_DEVICE" bs=1 skip="$BOOT_OFFSET" count=13 2>/dev/null)" = "sunxi-package" ] || return 1

	FLASH_IMAGE "$1" "$BOOT_DEVICE" "$BOOT_OFFSET" "Boot Package"
}

FLASH_KERNEL() {
	KERNEL_DEVICE=
	for PARTITION in $(sed -n 's/.*partitions=\([^ ]*\).*/\1/p' /proc/cmdline | tr ':' ' '); do
		[ "${PARTITION%%@*}" = boot ] && KERNEL_DEVICE="/dev/${PARTITION#*@}"
	done

	[ -b "$KERNEL_DEVICE" ] || return 1
	[ "$(dd if="$KERNEL_DEVICE" bs=8 count=1 2>/dev/null)" = "ANDROID!" ] || return 1

	KERNEL_PAGE=$(od -A n -t u4 -j 36 -N 4 "$KERNEL_DEVICE" | tr -d ' ')
	if [ "$(od -A n -t u4 -j 8 -N 4 "$KERNEL_DEVICE" | tr -d ' ')" -ne "$(wc -c <"$1")" ]; then
		echo "Kernel Size Differs, Keeping Current Kernel"
		return 0
	fi

	FLASH_IMAGE "$1" "$KERNEL_DEVICE" "$KERNEL_PAGE" "Kernel"
}

UPDATE_DEVICE_PACKAGE() {
	case "$BOARD" in
		rg28xx-h | rg34xx-h | rg34xx-sp | rg35xx-2024 | rg35xx-h | rg35xx-plus | rg35xx-pro | rg35xx-sp | rg40xx-h | rg40xx-v | rgcubexx-h | rgsp) ;;
		*) return 0 ;;
	esac
	[ -f "$NEW_PACKAGE/SHA256SUMS" ] || return 0

	echo "Verifying Device Package"
	PACKAGE_STAGE="$(mktemp -d /tmp/muos-package.XXXXXX)" || return 1

	for PACKAGE_FILE in "$CUR_PACKAGE"/*; do
		[ -f "$PACKAGE_FILE" ] && ln -s "$PACKAGE_FILE" "$PACKAGE_STAGE/${PACKAGE_FILE##*/}"
	done
	for PACKAGE_FILE in "$NEW_PACKAGE"/*; do
		rm -f "$PACKAGE_STAGE/${PACKAGE_FILE##*/}"
		cp -p "$PACKAGE_FILE" "$PACKAGE_STAGE/"
	done

	if ! (cd "$PACKAGE_STAGE" && sha256sum -c SHA256SUMS >/dev/null 2>&1) ||
		! /opt/muos/frontend/tool/muverify "$PACKAGE_STAGE/SHA256SUMS" "$PACKAGE_STAGE/SHA256SUMS.sig" >/dev/null 2>&1; then
		echo "Device Package Verification Failed, Skipping Kernel and Boot Package"
		rm -rf "$PACKAGE_STAGE"
		return 1
	fi

	for FLASH in "kernel.bin:FLASH_KERNEL" "boot_package.fex:FLASH_BOOT_PACKAGE"; do
		[ -f "$NEW_PACKAGE/${FLASH%%:*}" ] || continue
		"${FLASH#*:}" "$NEW_PACKAGE/${FLASH%%:*}"
		FLASH_RESULT=$?
		if [ "$FLASH_RESULT" -ne 0 ]; then
			rm -rf "$PACKAGE_STAGE"
			return "$FLASH_RESULT"
		fi
	done

	cp -p "$NEW_PACKAGE"/* "$CUR_PACKAGE/"
	rm -rf "$PACKAGE_STAGE"
}

UPDATE_DEVICE_PACKAGE
PACKAGE_RESULT=$?
rm -rf "$NEW_PACKAGE"

if [ "$PACKAGE_RESULT" -eq 2 ]; then
	echo "Boot Package Could Not Be Restored, Do Not Restart This Device"
	exit 1
fi

echo "Installing Compressed Library Pack"
/opt/muos/script/system/libpack.sh

cp -a "${DEV_SPEC}/${BOARD}/." "/opt/muos/device/"
rm -rf "${DEV_SPEC}"

echo "Refreshing Core Definitions"
SYNC_CHANGED=0
for SHIPPED in "$CORE_MANIFEST_DIR"/*/*.json; do
	[ -f "$SHIPPED" ] || continue
	SYSTEM=${SHIPPED##*/}
	SYNCED=$(CORE_MANIFEST_FIND "$CORE_MANIFEST_SYNC" "${SYSTEM%.json}") || continue
	[ -n "$(find "$SHIPPED" -newer "$SYNCED")" ] || continue
	cmp -s "$SHIPPED" "$SYNCED" && continue
	cp -p "$SHIPPED" "$SYNCED" && SYNC_CHANGED=1
done

if [ "$SYNC_CHANGED" -eq 1 ]; then
	/opt/muos/script/system/assign.sh >/dev/null 2>&1
	/opt/muos/script/system/catalogue.sh >/dev/null 2>&1
fi

echo "Scheduling Storage Space Reclaim"
mkdir -p /opt/muos/config/system/reclaim
touch /opt/muos/config/system/reclaim/rom /opt/muos/config/system/reclaim/sdcard /opt/muos/config/system/reclaim/usb

echo "Purging OS battery image flash"
rm -rf "/mnt/boot/bat"

echo "Purging MustardOS theme on User Data"
rm -rf "/run/muos/storage/theme/MustardOS"

echo "Removing Old Frontend Layout"
for OLD_BIN in /opt/muos/frontend/*; do
	[ -f "$OLD_BIN" ] && rm -f "$OLD_BIN"
done

echo "Syncing Filesystem"
sync

echo "Restarting Device"
/opt/muos/script/mux/quit.sh reboot osf
