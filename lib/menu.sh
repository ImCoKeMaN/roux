#!/bin/sh

ROUX_ASK() {
	printf '%s ' "$1" >&2
	IFS= read -r ROUX_ANSWER || ROUX_ANSWER=
	printf '%s' "$ROUX_ANSWER"
}

ROUX_PICK() {
	ROUX_PK_TITLE=$1
	shift
	printf '\n%s\n' "$ROUX_PK_TITLE" >&2
	ROUX_PK_N=0
	for ROUX_PK_ITEM in "$@"; do
		ROUX_PK_N=$((ROUX_PK_N + 1))
		printf '  %2d) %s\n' "$ROUX_PK_N" "$ROUX_PK_ITEM" >&2
	done
	ROUX_PK_CHOICE=$(ROUX_ASK "Choose 1-$ROUX_PK_N (blank to go back):")
	case "$ROUX_PK_CHOICE" in
		'' | *[!0-9]*) return 1 ;;
	esac
	[ "$ROUX_PK_CHOICE" -ge 1 ] && [ "$ROUX_PK_CHOICE" -le "$ROUX_PK_N" ] || return 1
	ROUX_PK_N=0
	for ROUX_PK_ITEM in "$@"; do
		ROUX_PK_N=$((ROUX_PK_N + 1))
		[ "$ROUX_PK_N" -ne "$ROUX_PK_CHOICE" ] || { printf '%s' "$ROUX_PK_ITEM"; return 0; }
	done
}

ROUX_SETS() {
	for ROUX_ST in "$ROUX_ROOT"/sets/*.list; do
		[ -f "$ROUX_ST" ] && basename "$ROUX_ST" .list
	done
}

ROUX_TARGETS() {
	for ROUX_TG in "$ROUX_ROOT"/config/platform/*.conf; do
		printf 'platform %s\n' "$(basename "$ROUX_TG" .conf)"
	done
	for ROUX_TG in "$ROUX_ROOT"/config/arch/*.conf; do
		printf 'architecture %s\n' "$(basename "$ROUX_TG" .conf)"
	done
}

ROUX_RUN_STEP() {
	"$ROUX_ROOT/roux" -a "$ROUX_ARCH" ${ROUX_PLATFORM:+-p "$ROUX_PLATFORM"} "$@" || printf '\nThat step did not finish. The log named above has the details.\n' >&2
	ROUX_ASK "Press Enter to continue." >/dev/null
}

ROUX_MENU() {
	while :; do
		printf '\n\033[1;33mRoux\033[0m  building for %s%s\n' "$ROUX_ARCH" "${ROUX_PLATFORM:+ ($ROUX_PLATFORM)}" >&2
		ROUX_MN=$(ROUX_PICK "What would you like to do?" \
			"Build the toolchain" \
			"Build a package set" \
			"Build an overlay to lay over a rootfs" \
			"Open the release builder" \
			"Set up the workspace from a release folder" \
			"Update the MustardOS repositories" \
			"Update the cores from the extra repository" \
			"List every recipe" \
			"Change architecture or platform" \
			"Quit") || continue
		case "$ROUX_MN" in
			"Build the toolchain") ROUX_RUN_STEP toolchain ;;
			"Build a package set" | "Build an overlay to lay over a rootfs")
				# shellcheck disable=SC2046
				ROUX_MN_SET=$(ROUX_PICK "Which set?" $(ROUX_SETS)) || continue
				if [ "$ROUX_MN" = "Build a package set" ]; then
					ROUX_RUN_STEP rootfs "$ROUX_MN_SET"
				else
					ROUX_RUN_STEP overlay "$ROUX_MN_SET"
				fi
				;;
			"Open the release builder") "$ROUX_ROOT/roux" release || : ;;
			"Set up the workspace from a release folder")
				ROUX_MN_DIR=$(ROUX_ASK "Release folder to copy from (it is only read):")
				[ -z "$ROUX_MN_DIR" ] || ROUX_RUN_STEP workspace-init "$ROUX_MN_DIR"
				;;
			"Update the MustardOS repositories") ROUX_RUN_STEP repos ;;
			"Update the cores from the extra repository") ROUX_RUN_STEP cores ;;
			"List every recipe") ROUX_RUN_STEP list ;;
			"Change architecture or platform")
				ROUX_MN_TARGET=$(ROUX_TARGETS | {
					set --
					while IFS= read -r ROUX_MN_LINE; do set -- "$@" "$ROUX_MN_LINE"; done
					ROUX_PICK "Build for which target?" "$@"
				}) || continue
				case "$ROUX_MN_TARGET" in
					"platform "*)
						ROUX_PLATFORM=${ROUX_MN_TARGET#platform }
						ROUX_ARCH=$(sed -n 's/^ROUX_ARCH=//p' "$ROUX_ROOT/config/platform/$ROUX_PLATFORM.conf")
						;;
					"architecture "*)
						ROUX_ARCH=${ROUX_MN_TARGET#architecture }
						ROUX_PLATFORM=
						;;
				esac
				;;
			Quit) return 0 ;;
		esac
	done
}
