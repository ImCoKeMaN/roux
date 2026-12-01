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
		python3 -I "$ROUX_ROOT/lib/recipes.py" show "$ROUX_RECIPE_CACHE" "$ROUX_OUT_ROOT/updates.json" "$ROUX_RC_NAME" \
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
				if UI_RUN_ACTION "Updating $ROUX_RC_NAME" python3 -I "$ROUX_ROOT/lib/recipes.py" bump "$ROUX_RECIPE_CACHE" "$ROUX_OUT_ROOT/updates.json" "$ROUX_RC_NAME" "$ROUX_SOURCES"; then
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
	while :; do
		ROUX_MN=$(UI_MENU "Roux" "Building for $ROUX_ARCH${ROUX_PLATFORM:+ ($ROUX_PLATFORM)}." \
			image "Build device images" \
			release "Build, verify and shrink release images" \
			set "Build a package set" \
			overlay "Build an overlay to lay over a rootfs" \
			toolchain "Build the cross toolchain" \
			builder "Open the release builder" \
			base "Base images" \
			repos "Update the MustardOS repositories" \
			recipes "Browse recipes, check and update them" \
			updates "Check recipes for upstream updates" \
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
			base) ROUX_MENU_BASE ;;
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
