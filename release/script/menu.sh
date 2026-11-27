#!/bin/sh

# shellcheck disable=SC2034

SELECT_PLATFORM() {
	PLATFORM_LINES=$(awk -F'|' '$1 !~ /^#/ && $1 != "" && !SEEN[$1]++ { print $1; print $1 }' "$PROJECT_CONF_ROOT/image.conf")
	PLATFORM_OLD_IFS=$IFS
	IFS='
'
	set -f
	# shellcheck disable=SC2086
	set -- $PLATFORM_LINES
	set +f
	IFS=$PLATFORM_OLD_IFS
	UI_MENU 'Release Platform' 'Select the release image family.' "$@"
}

SELECT_DEVICE() {
	DEVICE_LINES=$(awk -F'|' '$1 !~ /^#/ && $1 != "" && $2 != "" && !SEEN[$2]++ { print $2; print $1 " image" }' "$PROJECT_CONF_ROOT/image.conf")
	DEVICE_OLD_IFS=$IFS
	IFS='
'
	set -f
	# shellcheck disable=SC2086
	set -- $DEVICE_LINES
	set +f
	IFS=$DEVICE_OLD_IFS
	UI_MENU 'Release Device' 'Select a single device image.' "$@"
}

SELECT_BULK_DEVICES() {
	DEVICE_LINES=$(awk -F'|' '$1 !~ /^#/ && $1 != "" && $2 != "" && !SEEN[$2]++ { print $2; print $1 " image"; print "on" }' "$PROJECT_CONF_ROOT/image.conf")
	DEVICE_OLD_IFS=$IFS
	IFS='
'
	set -f
	# shellcheck disable=SC2086
	set -- $DEVICE_LINES
	set +f
	IFS=$DEVICE_OLD_IFS
	UI_CHECKLIST 'Bulk Release Devices' 'Select the device images to build, verify, compress, and upload.' "$@"
}

SELECT_ROOTFS_MODE() {
	UI_MENU 'Rootfs Source' 'Choose whether to refresh the rootfs or reuse the images already prepared in rootfs.' \
		refresh 'Refresh rootfs images from current source' \
		reuse 'Reuse existing prepared rootfs images'
}

BUILD_MENU() {
	BUILD_CHOICE=$(UI_MENU 'Build' 'Select a source build.' \
		frontend 'Build the MustardOS frontend' \
		back 'Return to the main menu') || return 0
	case "$BUILD_CHOICE" in
		frontend) RUN_ACTION frontend ;;
		back) return 0 ;;
	esac
}

IMAGE_MENU() {
	IMAGE_CHOICE=$(UI_MENU 'Images' 'Select an image operation.' \
		rootfs 'Update and sign one image family' \
		rootfs-single 'Update and sign a single device image' \
		rootfs-all 'Update and sign every image family' \
		verify-single 'Verify every signature in one device image' \
		verify-all 'Verify every signature in every device image' \
		compress 'Compress one image family' \
		compress-single 'Compress a single device image' \
		compress-all 'Compress every mapped image' \
		base-clean 'Clear unused space in every base image' \
		back 'Return to the main menu') || return 0
	case "$IMAGE_CHOICE" in
		rootfs)
			IMAGE_PLATFORM=$(SELECT_PLATFORM) || return 0
			ROOTFS_MODE=$(SELECT_ROOTFS_MODE) || return 0
			case "$ROOTFS_MODE" in refresh) RUN_ACTION rootfs "$IMAGE_PLATFORM" ;; reuse) RUN_ACTION rootfs "$IMAGE_PLATFORM" --reuse-rootfs ;; esac
			;;
		rootfs-single)
			IMAGE_DEVICE=$(SELECT_DEVICE) || return 0
			ROOTFS_MODE=$(SELECT_ROOTFS_MODE) || return 0
			case "$ROOTFS_MODE" in refresh) RUN_ACTION rootfs-single "$IMAGE_DEVICE" ;; reuse) RUN_ACTION rootfs-single "$IMAGE_DEVICE" --reuse-rootfs ;; esac
			;;
		rootfs-all)
			ROOTFS_MODE=$(SELECT_ROOTFS_MODE) || return 0
			if [ "$ROOTFS_MODE" = reuse ]; then
				UI_CONFIRM 'Confirm Rootfs Batch' 'Reuse every prepared rootfs, then rebuild and verify every release image family?' && RUN_ACTION rootfs-all --reuse-rootfs
			else
				UI_CONFIRM 'Confirm Rootfs Batch' 'Refresh every rootfs, then rebuild and verify every release image family?' && RUN_ACTION rootfs-all
			fi
			;;
		verify-single) IMAGE_DEVICE=$(SELECT_DEVICE) || return 0; RUN_ACTION verify-single "$IMAGE_DEVICE" ;;
		verify-all) UI_CONFIRM 'Confirm Image Verification' 'Verify every signature and integrity record in every mapped device image?' && RUN_ACTION verify-all ;;
		compress) IMAGE_PLATFORM=$(SELECT_PLATFORM) || return 0; RUN_ACTION compress "$IMAGE_PLATFORM" ;;
		compress-single) IMAGE_DEVICE=$(SELECT_DEVICE) || return 0; RUN_ACTION compress-single "$IMAGE_DEVICE" ;;
		compress-all) RUN_ACTION compress-all ;;
		base-clean) UI_CONFIRM 'Confirm Base Cleaning' 'Clear unused space in every base image in .base? Partition contents are checked and stay unchanged.' && RUN_ACTION base-clean ;;
		back) return 0 ;;
	esac
}

MAINTENANCE_MENU() {
	MAINTENANCE_CHOICE=$(UI_MENU 'Maintenance' 'Select a maintained release resource.' \
		translations 'Update installed translations' \
		language-source 'Regenerate source language JSON' \
		base-cores 'Download base core archives' \
		cheats 'Generate cheat archives' \
		portmaster 'Update the PortMaster archive' \
		back 'Return to the main menu') || return 0
	[ "$MAINTENANCE_CHOICE" = back ] || RUN_ACTION maintenance "$MAINTENANCE_CHOICE"
}

SELECT_TOOL_DEVICE() {
	UI_MENU 'Tool Target' 'Select the cross-compilation target.' \
		h700 'Allwinner H700' \
		a133p 'Allwinner A133P' \
		rk3326 'Rockchip RK3326'
}

TOOL_MENU() {
	TOOL_CHOICE=$(UI_MENU 'Tools' 'Select a tool or emulator build.' \
		retroarch 'Build RetroArch' \
		ppsspp 'Build PPSSPP' \
		scummvm 'Build ScummVM' \
		mupen64plus 'Build Mupen64Plus' \
		mke2fs 'Build static mke2fs' \
		back 'Return to the main menu') || return 0
	case "$TOOL_CHOICE" in
		back) return 0 ;;
		mke2fs) RUN_ACTION tool mke2fs ;;
		*) TOOL_DEVICE=$(SELECT_TOOL_DEVICE) || return 0; RUN_ACTION tool "$TOOL_CHOICE" "$TOOL_DEVICE" ;;
	esac
}

SELECT_UPLOAD_PROVIDER() {
	UI_MENU 'Upload Provider' 'Select the release upload service.' \
		gofile 'Upload with GoFile' \
		mega 'Upload with MEGA' \
		back 'Return to the main menu'
}

UPLOAD_MENU() {
	UPLOAD_PROVIDER=$(SELECT_UPLOAD_PROVIDER) || return 0
	[ "$UPLOAD_PROVIDER" = back ] && return 0
	UI_CONFIRM 'Confirm Upload' "Upload every compressed release through $UPLOAD_PROVIDER?" && \
		RUN_ACTION upload "$UPLOAD_PROVIDER"
}

BULK_MENU() {
	BULK_PROVIDER=$(SELECT_UPLOAD_PROVIDER) || return 0
	[ "$BULK_PROVIDER" = back ] && return 0
	BULK_DEVICES=$(SELECT_BULK_DEVICES) || return 0
	[ -n "$BULK_DEVICES" ] || { UI_MESSAGE 'No Devices Selected' 'Select at least one device image for the bulk release.'; return 0; }
	ROOTFS_MODE=$(SELECT_ROOTFS_MODE) || return 0
	BULK_OLD_IFS=$IFS
	IFS='
'
	set -f
	# shellcheck disable=SC2086
	set -- $BULK_DEVICES
	set +f
	IFS=$BULK_OLD_IFS
	BULK_SUMMARY=$(printf '%s, ' "$@")
	BULK_SUMMARY=${BULK_SUMMARY%, }
	if [ "$ROOTFS_MODE" = reuse ]; then
		UI_CONFIRM 'Confirm Bulk Release' "Reuse the prepared rootfs images, then build, verify, compress, and upload these images through $BULK_PROVIDER:\n\n$BULK_SUMMARY" && \
			RUN_ACTION bulk "$BULK_PROVIDER" --reuse-rootfs "$@"
	else
		UI_CONFIRM 'Confirm Bulk Release' "Refresh every platform rootfs, then build, verify, compress, and upload these images through $BULK_PROVIDER:\n\n$BULK_SUMMARY" && \
			RUN_ACTION bulk "$BULK_PROVIDER" "$@"
	fi
}

SETTINGS_MENU() {
	SETTINGS_REPO=$(UI_INPUT 'Repository Root' 'Absolute MustardOS repository root' "$MUOS_REPO_ROOT") || return 0
	SETTINGS_SIGNING=$(UI_INPUT 'Signing Root' 'Absolute signing-key directory' "$MUOS_SIGNING_ROOT") || return 0
	SETTINGS_TOOLCHAIN=$(UI_INPUT 'Toolchain Root' 'Absolute cross-compilation toolchain directory' "$MUOS_TOOLCHAIN_ROOT") || return 0
	SETTINGS_JOBS=$(UI_INPUT 'Parallel Jobs' 'Compilation job count' "$BUILDER_JOBS") || return 0
	SETTINGS_DEVICE=$(UI_INPUT 'Frontend Device' 'Frontend target such as ARM64_A53' "$FRONTEND_DEVICE") || return 0
	SETTINGS_BUILD=$(UI_MENU 'Frontend Build' 'Select the frontend build type.' release 'Production build' test 'Development build') || return 0
	SETTINGS_DEBUG=$(UI_MENU 'Frontend Output' 'Select build output detail.' 1 'Normal' 0 'Quiet' 2 'Verbose') || return 0
	SETTINGS_COMPRESS=$(UI_INPUT 'Compression Level' 'xz compression level from 1 to 9' "$COMPRESS_LEVEL") || return 0

	MUOS_REPO_ROOT=$SETTINGS_REPO
	MUOS_SIGNING_ROOT=$SETTINGS_SIGNING
	MUOS_TOOLCHAIN_ROOT=$SETTINGS_TOOLCHAIN
	BUILDER_JOBS=$SETTINGS_JOBS
	FRONTEND_DEVICE=$SETTINGS_DEVICE
	FRONTEND_BUILD=$SETTINGS_BUILD
	FRONTEND_DEBUG=$SETTINGS_DEBUG
	COMPRESS_LEVEL=$SETTINGS_COMPRESS
	if SAVE_SETTINGS; then
		APPLY_PATHS
		UI_MESSAGE 'Settings Saved' "Builder settings were written to:
$BUILDER_SETTINGS"
	else
		UI_MESSAGE 'Invalid Settings' 'The settings were not saved. Review the terminal output.'
	fi
}

BUILDER_MENU() {
	UI_FROM_MENU=1
	while :; do
		MAIN_CHOICE=$(UI_MENU 'MustardOS Builder' 'Build, create, sign, and maintain MustardOS releases.' \
			build 'Build source components' \
			images 'Create and update release images' \
			bulk 'Update, compress, and upload all images' \
			packages 'Rebuild and verify release signatures' \
			update 'Create the update archive' \
			maintenance 'Update maintained release data' \
			tools 'Build emulator and system tools' \
			uploads 'Upload compressed releases' \
			settings 'Change builder variables' \
			quit 'Exit') || return 0
		case "$MAIN_CHOICE" in
			build) BUILD_MENU ;;
			images) IMAGE_MENU ;;
			bulk) BULK_MENU ;;
			packages) UI_CONFIRM 'Confirm Signature Refresh' 'Rebuild frontend verification data, then refresh and verify every device package signature?' && RUN_ACTION packages ;;
			update) UI_CONFIRM 'Confirm Update Archive' 'Refresh the update device information, then create and verify a new update archive?' && RUN_ACTION update ;;
			maintenance) MAINTENANCE_MENU ;;
			tools) TOOL_MENU ;;
			uploads) UPLOAD_MENU ;;
			settings) SETTINGS_MENU ;;
			quit) return 0 ;;
		esac
	done
}
