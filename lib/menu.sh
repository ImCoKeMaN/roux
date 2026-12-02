#!/bin/sh

ROUX_MENU_LOGS() {
	UI_LOG_ROOT=$ROUX_WORKSPACE/log/roux
	UI_FROM_MENU=1
	mkdir -p "$UI_LOG_ROOT" "$ROUX_WORKSPACE/var"
}

ROUX_MENU_RUN() {
	ROUX_MR_TITLE=$1
	shift
	ROUX_MENU_LOGS
	if UI_RUN_ACTION "$ROUX_MR_TITLE" "$ROUX_ROOT/roux" -a "$ROUX_ARCH" ${ROUX_PLATFORM:+-p "$ROUX_PLATFORM"} "$@"; then
		UI_MESSAGE "$ROUX_MR_TITLE" "Finished in $UI_ELAPSED.\n\nLog: $UI_ACTION_LOG"
	fi
	return 0
}

ROUX_MENU_SHOW() {
	ROUX_MENU_LOGS
	ROUX_MS_TITLE=$1
	shift
	"$@" >"$ROUX_WORKSPACE/var/menu.txt" 2>&1 || :
	UI_TEXT_FILE "$ROUX_MS_TITLE" "$ROUX_WORKSPACE/var/menu.txt" top
	rm -f "$ROUX_WORKSPACE/var/menu.txt"
}

ROUX_MENU_PICK_DEVICES() {
	ROUX_MPD_TITLE=$1
	set --
	ROUX_MPD_ROWS=$(ROUX_DEVICE_ROWS)
	ROUX_MPD_IFS=$IFS
	IFS='
'
	for ROUX_MPD_ROW in $ROUX_MPD_ROWS; do
		ROUX_MPD_PLATFORM=$(printf '%s' "${ROUX_MPD_ROW%%|*}" | tr '[:upper:]' '[:lower:]')
		ROUX_MPD_REST=${ROUX_MPD_ROW#*|}
		set -- "$@" "${ROUX_MPD_REST%%|*}" "$ROUX_MPD_PLATFORM, rootfs on partition ${ROUX_MPD_REST#*|}" off
	done
	IFS=$ROUX_MPD_IFS
	UI_CHECKLIST "$ROUX_MPD_TITLE" "Space ticks a device, a ticks them all, Enter carries on." "$@" | tr '\n' ' '
}

ROUX_MENU_SET() {
	set --
	for ROUX_MS_FILE in "$ROUX_ROOT"/sets/*.list; do
		[ -f "$ROUX_MS_FILE" ] || continue
		ROUX_MS_NAME=$(basename "$ROUX_MS_FILE" .list)
		set -- "$@" "$ROUX_MS_NAME" "$(grep -cv '^[[:space:]]*\(#\|$\)' "$ROUX_MS_FILE") entries"
	done
	UI_MENU "$1" "Sets live in sets/*.list." "$@"
}

ROUX_MENU_TARGET() {
	set --
	for ROUX_MT_FILE in "$ROUX_ROOT"/config/platform/*.conf; do
		ROUX_MT_NAME=$(basename "$ROUX_MT_FILE" .conf)
		set -- "$@" "$ROUX_MT_NAME" "platform, $(sed -n 's/^ROUX_ARCH=//p' "$ROUX_MT_FILE")"
	done
	for ROUX_MT_FILE in "$ROUX_ROOT"/config/arch/*.conf; do
		ROUX_MT_NAME=$(basename "$ROUX_MT_FILE" .conf)
		set -- "$@" "$ROUX_MT_NAME" "architecture only, no platform"
	done
	ROUX_MT_PICK=$(UI_MENU "Build for" "A platform builds its own variants of the packages that need them." "$@") || return 0
	if [ -f "$ROUX_ROOT/config/platform/$ROUX_MT_PICK.conf" ]; then
		ROUX_PLATFORM=$ROUX_MT_PICK
		ROUX_ARCH=$(sed -n 's/^ROUX_ARCH=//p' "$ROUX_ROOT/config/platform/$ROUX_PLATFORM.conf")
	else
		ROUX_ARCH=$ROUX_MT_PICK
		ROUX_PLATFORM=
	fi
}

ROUX_LOCAL_SET() {
	ROUX_LS_FILE=$ROUX_ROOT/config/local.conf
	ROUX_LS_VALUE=$(printf '%s' "$2" | sed "s/'/'\\\\''/g")
	touch "$ROUX_LS_FILE"
	grep -v "^$1=" "$ROUX_LS_FILE" >"$ROUX_LS_FILE.new" || :
	printf "%s=\${%s:-'%s'}\n" "$1" "$1" "$ROUX_LS_VALUE" >>"$ROUX_LS_FILE.new"
	mv -f "$ROUX_LS_FILE.new" "$ROUX_LS_FILE"
}

ROUX_MENU_SETTINGS() {
	ROUX_MS_RESULT=$(UI_FORM "Roux settings" "Saved to config/local.conf. Environment variables still win for a single run." \
		ROUX_REPO_ROOT "Repositories folder" "$ROUX_REPO_ROOT" '' \
		ROUX_WORKSPACE "Workspace folder" "$ROUX_WORKSPACE" '' \
		ROUX_PARALLEL "Packages at once" "$ROUX_PARALLEL" '#' \
		ROUX_JOBS "Jobs per package" "$ROUX_JOBS" '#' \
		ROUX_CCACHE "ccache" "$ROUX_CCACHE" 'auto:When installed|1:Always|0:Never' \
		ROUX_RELEASE_TOOLCHAIN "Frontend toolchain" "$ROUX_RELEASE_TOOLCHAIN" 'roux:Roux|builder:Release builder') || return 0
	ROUX_MS_IFS=$IFS
	IFS='
'
	for ROUX_MS_LINE in $ROUX_MS_RESULT; do
		ROUX_LOCAL_SET "${ROUX_MS_LINE%%=*}" "${ROUX_MS_LINE#*=}"
		eval "${ROUX_MS_LINE%%=*}=\${ROUX_MS_LINE#*=}"
	done
	IFS=$ROUX_MS_IFS
	export ROUX_WORKSPACE ROUX_JOBS
	UI_MESSAGE "Roux settings" "Saved to $ROUX_ROOT/config/local.conf"
}

ROUX_MENU_RECIPES() {
	ROUX_MENU_LOGS
	while :; do
		set --
		ROUX_MR_ROWS=$(python3 -I "$ROUX_ROOT/lib/recipes.py" rows "$ROUX_RECIPE_CACHE" "$ROUX_OUT_ROOT/updates.json")
		ROUX_MR_IFS=$IFS
		IFS='
'
		for ROUX_MR_ROW in $ROUX_MR_ROWS; do
			set -- "$@" "${ROUX_MR_ROW%%	*}" "${ROUX_MR_ROW#*	}"
		done
		IFS=$ROUX_MR_IFS
		ROUX_MR_PICK=$(UI_MENU "Recipes" "Enter shows a recipe, / filters by name, version, group or update." "$@") || return 0
		ROUX_MENU_RECIPE "$ROUX_MR_PICK"
	done
}

ROUX_MENU_RECIPE() {
	ROUX_RC_NAME=$1
	ROUX_RC_TEXT=$ROUX_WORKSPACE/var/recipe.txt
	while :; do
		ROUX_MENU_ACTIONS=1 python3 -I "$ROUX_ROOT/lib/recipes.py" show "$ROUX_RECIPE_CACHE" "$ROUX_OUT_ROOT/updates.json" "$ROUX_RC_NAME" \
			>"$ROUX_RC_TEXT" 2>"$ROUX_RC_TEXT.actions" || return 0
		ROUX_RC_ACTIONS=$(sed -n 's/^ACTIONS //p' "$ROUX_RC_TEXT.actions")
		set --
		for ROUX_RC_ACTION in $ROUX_RC_ACTIONS; do
			case "$ROUX_RC_ACTION" in
				check) set -- "$@" check "Check upstream for a newer version now" ;;
				update) set -- "$@" update "Update the recipe to the newer version" ;;
				build) set -- "$@" build "Build it, with everything it needs" ;;
			esac
		done
		set -- "$@" back "Back to the recipes"
		ROUX_RC_PICK=$(UI_MENU "$ROUX_RC_NAME" "$(cat "$ROUX_RC_TEXT")" "$@") || break
		case "$ROUX_RC_PICK" in
			check)
				ROUX_UPDATES "$ROUX_RC_NAME" >"$ROUX_RC_TEXT.check" 2>&1 || UI_TEXT_FILE "Could not check $ROUX_RC_NAME" "$ROUX_RC_TEXT.check" top
				;;
			update)
				ROUX_RC_WARN=
				grep -q "new major version" "$ROUX_RC_TEXT" && ROUX_RC_WARN="\n\nThis is a new major version, which may break what depends on it."
				UI_CONFIRM "Update $ROUX_RC_NAME" "Roux downloads the newer source, records its sha256, and changes version and sha256 in the recipe. Patches may need updating before it builds.$ROUX_RC_WARN\n\nUpdate it now?" || continue
				if UI_RUN_ACTION "Updating $ROUX_RC_NAME" "$ROUX_ROOT/roux" -a "$ROUX_ARCH" bump "$ROUX_RC_NAME"; then
					UI_CONFIRM "$ROUX_RC_NAME updated" "$(sed -n 's/^[0-9:]*  //p' "$UI_ACTION_LOG" | grep -v '^Downloaded ' | tail -n 8)\n\nBuild it now?" &&
						ROUX_MENU_RUN "Building $ROUX_RC_NAME" build "$ROUX_RC_NAME"
				fi
				;;
			build) ROUX_MENU_RUN "Building $ROUX_RC_NAME" build "$ROUX_RC_NAME" ;;
			back) break ;;
		esac
	done
	rm -f "$ROUX_RC_TEXT" "$ROUX_RC_TEXT.actions" "$ROUX_RC_TEXT.check"
}

ROUX_MENU_PICK_ROWS() {
	ROUX_MP_ROWS=$1
	ROUX_MP_TITLE=$2
	ROUX_MP_TEXT=$3
	ROUX_MP_IFS=$IFS
	IFS='
'
	set --
	for ROUX_MP_ROW in $ROUX_MP_ROWS; do
		set -- "$@" "${ROUX_MP_ROW%%	*}" "${ROUX_MP_ROW#*	}"
	done
	IFS=$ROUX_MP_IFS
	[ "$#" -gt 0 ] || { UI_MESSAGE "$ROUX_MP_TITLE" "There is nothing to show yet."; return 1; }
	UI_MENU "$ROUX_MP_TITLE" "$ROUX_MP_TEXT" "$@"
}

ROUX_MENU_DEVICES() {
	ROUX_MENU_LOGS
	while :; do
		ROUX_MV_PICK=$(ROUX_MENU_PICK_ROWS "$(ROUX_INFO device-rows)" "Devices" "Enter shows a device: its layout, boot sources, base kit and last image.") || return 0
		ROUX_MENU_DEVICE "$ROUX_MV_PICK"
	done
}

ROUX_MENU_DEVICE() {
	ROUX_DV_NAME=$1
	ROUX_DV_LOWER=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
	ROUX_DV_TEXT=$ROUX_WORKSPACE/var/device.txt
	while :; do
		ROUX_MENU_ACTIONS=1 ROUX_INFO device "$ROUX_DV_NAME" >"$ROUX_DV_TEXT" 2>"$ROUX_DV_TEXT.actions" || return 0
		set --
		for ROUX_DV_ACTION in $(sed -n 's/^ACTIONS //p' "$ROUX_DV_TEXT.actions"); do
			case "$ROUX_DV_ACTION" in
				image) set -- "$@" image "Build its image" ;;
				boot) set -- "$@" boot "Build its kernel and boot parts" ;;
				unpack) set -- "$@" unpack "Unpack its base kit's boot partition to compare" ;;
			esac
		done
		set -- "$@" back "Back to the devices"
		ROUX_DV_PICK=$(UI_MENU "$ROUX_DV_NAME" "$(cat "$ROUX_DV_TEXT")" "$@") || break
		case "$ROUX_DV_PICK" in
			image) ROUX_MENU_RUN "Building the $ROUX_DV_NAME image" image "$ROUX_DV_NAME" ;;
			boot) ROUX_MENU_RUN "Building the $ROUX_DV_NAME boot parts" boot build "$ROUX_DV_LOWER" ;;
			unpack) ROUX_MENU_RUN "Unpacking the $ROUX_DV_NAME boot partition" boot unpack "$ROUX_DV_LOWER" ;;
			back) break ;;
		esac
	done
	rm -f "$ROUX_DV_TEXT" "$ROUX_DV_TEXT.actions"
}

ROUX_MENU_BOOT() {
	ROUX_MENU_LOGS
	while :; do
		ROUX_MB_ROWS=$(printf 'all\tBuild the boot parts of every device\n'; ROUX_BOOT_LIST | tail -n +2 | sed -E 's/^([^ ]+) +/\1\t/')
		ROUX_MB_PICK=$(ROUX_MENU_PICK_ROWS "$ROUX_MB_ROWS" "Boot and kernels" \
			"Sources in boot/ (from the factory repository): Allwinner device trees and boot packages around the vendor kernels, and Rockchip kernels built from source. Output goes to workspace/boot.") || return 0
		if [ "$ROUX_MB_PICK" = all ]; then
			ROUX_MENU_RUN "Building every device's boot parts" boot build all
			continue
		fi
		while :; do
			set -- build "Build the boot parts into workspace/boot/$ROUX_MB_PICK"
			[ ! -d "$ROUX_ROOT/images/base/$ROUX_MB_PICK" ] || set -- "$@" unpack "Unpack the base kit's boot partition to compare"
			set -- "$@" back "Back to the boot list"
			ROUX_MB_DO=$(UI_MENU "$ROUX_MB_PICK" "$(ROUX_BOOT_SHOW "$ROUX_MB_PICK" 2>&1)" "$@") || break
			case "$ROUX_MB_DO" in
				build) ROUX_MENU_RUN "Building the $ROUX_MB_PICK boot parts" boot build "$ROUX_MB_PICK" ;;
				unpack) ROUX_MENU_RUN "Unpacking the $ROUX_MB_PICK boot partition" boot unpack "$ROUX_MB_PICK" ;;
				back) break ;;
			esac
		done
	done
}

ROUX_MENU_DISK_MEASURE() {
	UI_RUN_ACTION "Measuring disk use" sh -c '"$1" -a "$2" disk >"$3"' sh "$ROUX_ROOT/roux" "$ROUX_ARCH" "$1"
}

ROUX_MENU_DISK() {
	ROUX_MENU_LOGS
	ROUX_DK_TEXT=$ROUX_WORKSPACE/var/disk.txt
	if ! ROUX_INFO disk --cached >"$ROUX_DK_TEXT" 2>/dev/null; then
		ROUX_MENU_DISK_MEASURE "$ROUX_DK_TEXT" || return 0
	fi
	while :; do
		ROUX_DK_PICK=$(UI_MENU "Disk use" "$(sed -n '/^Measured/p;/^WHERE/,/^Free space/p' "$ROUX_DK_TEXT" | grep -v '^-')" \
			measure "Measure again" \
			sources "Remove unused sources: $(awk '$1 == "sources" { print $3, $4 }' "$ROUX_DK_TEXT")" \
			builds "Remove finished build trees: $(awk '$1 == "builds" { print $3, $4 }' "$ROUX_DK_TEXT")" \
			orphans "Remove leftovers of removed recipes: $(awk '$1 == "orphans" { print $3, $4 }' "$ROUX_DK_TEXT")" \
			base "Remove joined base images: $(awk '$1 == "base" { print $3, $4 }' "$ROUX_DK_TEXT")" \
			back "Back") || break
		case "$ROUX_DK_PICK" in
			back) break ;;
			measure)
				ROUX_MENU_DISK_MEASURE "$ROUX_DK_TEXT" || break
				continue
				;;
		esac
		ROUX_INFO tidy "$ROUX_DK_PICK" >"$ROUX_DK_TEXT.list" 2>&1 || :
		UI_CONFIRM "Remove $ROUX_DK_PICK" "$(grep -v '^Measur' "$ROUX_DK_TEXT.list" | head -n 14 | grep -v '^Nothing was removed')\n\nRemove these?" || continue
		ROUX_MENU_RUN "Removing $ROUX_DK_PICK" tidy "$ROUX_DK_PICK" --yes
		ROUX_MENU_DISK_MEASURE "$ROUX_DK_TEXT" || break
	done
	rm -f "$ROUX_DK_TEXT" "$ROUX_DK_TEXT.list"
}

ROUX_MENU_HISTORY() {
	ROUX_MENU_LOGS
	while :; do
		ROUX_HS_PICK=$(UI_MENU "Build history" "Every package Roux builds is recorded in output/history.tsv." \
			recent "The latest builds" \
			failed "Packages failing now, to open their logs" \
			slow "The slowest packages" \
			back "Back") || return 0
		case "$ROUX_HS_PICK" in
			recent | slow) ROUX_MENU_SHOW "Build history" ROUX_INFO history "$ROUX_HS_PICK" ;;
			failed)
				ROUX_HS_LOG=$(ROUX_MENU_PICK_ROWS "$(ROUX_INFO failed-rows)" "Failing packages" "Enter opens the package's log.") || continue
				UI_TEXT_FILE "$ROUX_HS_LOG" "$ROUX_HS_LOG"
				;;
			back) return 0 ;;
		esac
	done
}

ROUX_MENU_BASE() {
	while :; do
		ROUX_MB_PICK=$(UI_MENU "Base images" "Kits in images/base hold each device's stock partitions before the rootfs." \
			list "List the base images and their parts" \
			rip "Rip a stock card or image for a new device" \
			back "Back") || return 0
		case "$ROUX_MB_PICK" in
			list) ROUX_MENU_SHOW "Base images" ROUX_BASE_LIST ;;
			rip)
				ROUX_MB_DEVICE=$(UI_INPUT "Rip a stock card" "Name for the new device, such as gkd-bubble" "") || continue
				[ -n "$ROUX_MB_DEVICE" ] || continue
				ROUX_MB_SRC=$(UI_INPUT "Rip a stock card" "Card or image to read, such as /dev/sdd" "") || continue
				[ -n "$ROUX_MB_SRC" ] || continue
				ROUX_MENU_RUN "Ripping $ROUX_MB_DEVICE" base rip "$ROUX_MB_DEVICE" "$ROUX_MB_SRC"
				;;
			back) return 0 ;;
		esac
	done
}

ROUX_MENU() {
	UI_DISK_PATH=$ROUX_OUT_ROOT
	export UI_DISK_PATH
	while :; do
		ROUX_MN=$(UI_MENU "Roux" "Building for $ROUX_ARCH${ROUX_PLATFORM:+ ($ROUX_PLATFORM)}." \
			devices "Devices" \
			image "Build device images" \
			release "Build, verify and shrink release images" \
			set "Build a package set" \
			overlay "Build an overlay to lay over a rootfs" \
			toolchain "Build the cross toolchain" \
			builder "Open the release builder" \
			base "Base images" \
			boot "Boot and kernels" \
			repos "Update the MustardOS repositories" \
			recipes "Browse recipes, check and update them" \
			updates "Check recipes for upstream updates" \
			health "Health check" \
			disk "Disk use and cleanup" \
			history "Build history" \
			target "Change architecture or platform" \
			settings "Settings" \
			quit "Quit") || return 0
		case "$ROUX_MN" in
			image | release)
				ROUX_MN_DEVICES=$(ROUX_MENU_PICK_DEVICES "Which devices?")
				[ -n "${ROUX_MN_DEVICES% }" ] || continue
				if [ "$ROUX_MN" = image ]; then
					ROUX_MENU_RUN "Building images" image $ROUX_MN_DEVICES
				else
					ROUX_MENU_RUN "Building release images" release $ROUX_MN_DEVICES
				fi
				;;
			set)
				ROUX_MN_SET=$(ROUX_MENU_SET "Which set?") || continue
				ROUX_MENU_RUN "Building $ROUX_MN_SET" rootfs "$ROUX_MN_SET"
				;;
			overlay)
				ROUX_MN_SET=$(ROUX_MENU_SET "Overlay of which set?") || continue
				ROUX_MENU_RUN "Building the $ROUX_MN_SET overlay" overlay "$ROUX_MN_SET"
				;;
			toolchain) ROUX_MENU_RUN "Building the toolchain" toolchain ;;
			builder) "$ROUX_ROOT/roux" -a "$ROUX_ARCH" release || : ;;
			devices) ROUX_MENU_DEVICES ;;
			base) ROUX_MENU_BASE ;;
			boot) ROUX_MENU_BOOT ;;
			health) ROUX_MENU_SHOW "Health check" ROUX_INFO health ;;
			disk) ROUX_MENU_DISK ;;
			history) ROUX_MENU_HISTORY ;;
			repos) ROUX_MENU_RUN "Updating the repositories" repos ;;
			recipes) ROUX_MENU_RECIPES ;;
			updates)
				ROUX_MENU_LOGS
				if UI_RUN_ACTION "Checking for updates" "$ROUX_ROOT/roux" -a "$ROUX_ARCH" updates; then
					ROUX_UPDATES_REPORT >"$ROUX_WORKSPACE/var/updates.txt" 2>&1 || :
					UI_TEXT_FILE "Recipe updates" "$ROUX_WORKSPACE/var/updates.txt" top
					rm -f "$ROUX_WORKSPACE/var/updates.txt"
				fi
				;;
			target) ROUX_MENU_TARGET ;;
			settings) ROUX_MENU_SETTINGS ;;
			quit) return 0 ;;
		esac
	done
}
