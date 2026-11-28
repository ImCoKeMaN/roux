#!/bin/sh

SET_UI_COLOURS() {
	[ "$UI_COMMAND" = whiptail ] || return 0
	case "${COLORTERM:-}:${TERM:-}" in
		truecolor:*|TRUECOLOR:*|24bit:*|24BIT:*|*:*-direct|*:*-truecolor)
			UI_COLOUR_TEXT='#E8E8E8'
			UI_COLOUR_DIM='#A5B2B5'
			UI_COLOUR_BACKGROUND='#100808'
			UI_COLOUR_ACCENT='#CBAA0F'
			UI_COLOUR_BORDER='#EFD614'
			;;
		*)
			UI_COLOUR_TEXT=lightgray
			UI_COLOUR_DIM=lightgray
			UI_COLOUR_BACKGROUND=black
			UI_COLOUR_ACCENT=brown
			UI_COLOUR_BORDER=brown
			;;
	esac
	NEWT_COLORS="root=$UI_COLOUR_TEXT,$UI_COLOUR_BACKGROUND
border=$UI_COLOUR_BORDER,$UI_COLOUR_BORDER
window=$UI_COLOUR_TEXT,$UI_COLOUR_BACKGROUND
shadow=$UI_COLOUR_BACKGROUND,$UI_COLOUR_BACKGROUND
title=$UI_COLOUR_BACKGROUND,$UI_COLOUR_BORDER
button=$UI_COLOUR_TEXT,$UI_COLOUR_BACKGROUND
actbutton=$UI_COLOUR_BACKGROUND,$UI_COLOUR_ACCENT
checkbox=$UI_COLOUR_ACCENT,$UI_COLOUR_BACKGROUND
actcheckbox=$UI_COLOUR_BACKGROUND,$UI_COLOUR_ACCENT
entry=$UI_COLOUR_TEXT,$UI_COLOUR_BACKGROUND
label=$UI_COLOUR_TEXT,$UI_COLOUR_BACKGROUND
listbox=$UI_COLOUR_TEXT,$UI_COLOUR_BACKGROUND
actlistbox=$UI_COLOUR_BACKGROUND,$UI_COLOUR_ACCENT
sellistbox=$UI_COLOUR_ACCENT,$UI_COLOUR_BACKGROUND
actsellistbox=$UI_COLOUR_BACKGROUND,$UI_COLOUR_ACCENT
textbox=$UI_COLOUR_TEXT,$UI_COLOUR_BACKGROUND
acttextbox=$UI_COLOUR_BACKGROUND,$UI_COLOUR_ACCENT
helpline=$UI_COLOUR_DIM,$UI_COLOUR_BACKGROUND
roottext=$UI_COLOUR_TEXT,$UI_COLOUR_BACKGROUND
emptyscale=$UI_COLOUR_DIM,$UI_COLOUR_BACKGROUND
fullscale=$UI_COLOUR_BACKGROUND,$UI_COLOUR_ACCENT
disentry=$UI_COLOUR_DIM,$UI_COLOUR_BACKGROUND
compactbutton=$UI_COLOUR_ACCENT,$UI_COLOUR_BACKGROUND"
	export NEWT_COLORS
}

DETECT_UI() {
	case "$BUILDER_UI" in
		auto)
			if [ -t 0 ] && [ -t 1 ] && [ -t 2 ] && command -v whiptail >/dev/null 2>&1; then
				UI_COMMAND=whiptail
			else
				UI_COMMAND=terminal
			fi
			;;
		whiptail)
			command -v "$BUILDER_UI" >/dev/null 2>&1 || {
				printf "Requested interface is unavailable: %s\n" "$BUILDER_UI" >&2
				return 1
			}
			UI_COMMAND=$BUILDER_UI
			;;
		terminal)
			UI_COMMAND=terminal
			;;
		*)
			printf "Invalid BUILDER_UI value: %s\n" "$BUILDER_UI" >&2
			return 1
			;;
	esac
	SET_UI_COLOURS
}

UI_MENU() {
	UI_TITLE=$1
	UI_TEXT=$2
	shift 2

	if [ "$UI_COMMAND" != terminal ]; then
		"$UI_COMMAND" --clear --title "$UI_TITLE" --menu "$UI_TEXT" 22 78 14 "$@" 3>&1 1>&2 2>&3
		return $?
	fi

	printf "\n%s\n%s\n" "$UI_TITLE" "$UI_TEXT" >&2
	UI_INDEX=0
	UI_TAGS=
	while [ "$#" -gt 1 ]; do
		UI_INDEX=$((UI_INDEX + 1))
		UI_TAG=$1
		UI_DESCRIPTION=$2
		shift 2
		printf "  %2d) %-20s %s\n" "$UI_INDEX" "$UI_TAG" "$UI_DESCRIPTION" >&2
		UI_TAGS="${UI_TAGS}${UI_TAGS:+ }$UI_TAG"
	done
	printf "Select [1-%s]: " "$UI_INDEX" >&2
	IFS= read -r UI_PICK || return 1
	case "$UI_PICK" in
		''|*[!0-9]*) return 1 ;;
	esac
	[ "$UI_PICK" -ge 1 ] 2>/dev/null && [ "$UI_PICK" -le "$UI_INDEX" ] || return 1
	UI_INDEX=1
	for UI_TAG in $UI_TAGS; do
		if [ "$UI_INDEX" -eq "$UI_PICK" ]; then
			printf '%s' "$UI_TAG"
			return 0
		fi
		UI_INDEX=$((UI_INDEX + 1))
	done
	return 1
}

UI_CHECKLIST() {
	UI_TITLE=$1
	UI_TEXT=$2
	shift 2

	if [ "$UI_COMMAND" != terminal ]; then
		"$UI_COMMAND" --clear --separate-output --title "$UI_TITLE" --checklist "$UI_TEXT" 24 82 16 "$@" 3>&1 1>&2 2>&3
		return $?
	fi

	printf "\n%s\n%s\n" "$UI_TITLE" "$UI_TEXT" >&2
	UI_INDEX=0
	UI_TAGS=
	while [ "$#" -gt 2 ]; do
		UI_INDEX=$((UI_INDEX + 1))
		UI_TAG=$1
		UI_DESCRIPTION=$2
		shift 3
		printf "  %2d) %-22s %s\n" "$UI_INDEX" "$UI_TAG" "$UI_DESCRIPTION" >&2
		UI_TAGS="${UI_TAGS}${UI_TAGS:+ }$UI_TAG"
	done
	printf 'Select device numbers separated by spaces [all]: ' >&2
	IFS= read -r UI_PICKS || return 1
	[ -n "$UI_PICKS" ] || UI_PICKS=$(seq 1 "$UI_INDEX")
	UI_RESULT=
	for UI_PICK in $UI_PICKS; do
		case "$UI_PICK" in ''|*[!0-9]*) return 1 ;; esac
		[ "$UI_PICK" -ge 1 ] 2>/dev/null && [ "$UI_PICK" -le "$UI_INDEX" ] || return 1
		UI_CURRENT=1
		for UI_TAG in $UI_TAGS; do
			if [ "$UI_CURRENT" -eq "$UI_PICK" ]; then
				case " $UI_RESULT " in *" $UI_TAG "*) ;; *) UI_RESULT="${UI_RESULT}${UI_RESULT:+
}$UI_TAG" ;; esac
				break
			fi
			UI_CURRENT=$((UI_CURRENT + 1))
		done
	done
	printf '%s\n' "$UI_RESULT"
}

UI_INPUT() {
	UI_TITLE=$1
	UI_TEXT=$2
	UI_DEFAULT=$3
	if [ "$UI_COMMAND" != terminal ]; then
		"$UI_COMMAND" --clear --title "$UI_TITLE" --inputbox "$UI_TEXT" 10 72 "$UI_DEFAULT" 3>&1 1>&2 2>&3
		return $?
	fi
	printf "\n%s\n%s [%s]: " "$UI_TITLE" "$UI_TEXT" "$UI_DEFAULT" >&2
	IFS= read -r UI_VALUE || return 1
	printf '%s' "${UI_VALUE:-$UI_DEFAULT}"
}

UI_CONFIRM() {
	UI_TITLE=$1
	UI_TEXT=$2
	if [ "$UI_COMMAND" != terminal ]; then
		"$UI_COMMAND" --clear --title "$UI_TITLE" --yesno "$UI_TEXT" 12 72
		return $?
	fi
	printf "\n%s\n%s [y/N]: " "$UI_TITLE" "$UI_TEXT" >&2
	IFS= read -r UI_ANSWER || return 1
	case "$UI_ANSWER" in
		y|Y|yes|YES) return 0 ;;
		*) return 1 ;;
	esac
}

UI_MESSAGE() {
	UI_TITLE=$1
	UI_TEXT=$2
	if [ "$UI_COMMAND" != terminal ]; then
		"$UI_COMMAND" --clear --title "$UI_TITLE" --msgbox "$UI_TEXT" 12 72
	else
		printf "\n%s\n%s\n" "$UI_TITLE" "$UI_TEXT" >&2
	fi
}

UI_SIZE() {
	UI_ROWS=24
	UI_COLS=80
	UI_SIZE_READ=$(stty size 2>/dev/null </dev/tty || true)
	case "$UI_SIZE_READ" in
		*[0-9]\ [0-9]*)
			UI_ROWS=${UI_SIZE_READ% *}
			UI_COLS=${UI_SIZE_READ#* }
			;;
	esac
	UI_ROWS=$((UI_ROWS - 2))
	UI_COLS=$((UI_COLS - 4))
	[ "$UI_ROWS" -ge 10 ] || UI_ROWS=10
	[ "$UI_COLS" -ge 40 ] || UI_COLS=40
}

UI_TEXT_FILE() {
	UI_TITLE=$1
	UI_FILE=$2
	if [ "$UI_COMMAND" != terminal ]; then
		UI_SIZE
		"$UI_COMMAND" --clear --title "$UI_TITLE" --textbox "$UI_FILE" "$UI_ROWS" "$UI_COLS"
	else
		printf '\n%s\n' "$UI_TITLE" >&2
		cat "$UI_FILE" >&2
	fi
}

UI_LOG_KEEP=${UI_LOG_KEEP:-20}
UI_CURSOR_PID=

UI_HIDE_CURSOR() {
	[ "$UI_COMMAND" = whiptail ] || return 0
	printf '\033[?25l' >/dev/tty 2>/dev/null || true
	UI_CURSOR_PARENT=$$
	(
		trap 'exit 0' HUP INT TERM
		while kill -0 "$UI_CURSOR_PARENT" 2>/dev/null; do
			printf '\033[?25l' >/dev/tty 2>/dev/null || true
			sleep 1
		done
	) &
	UI_CURSOR_PID=$!
}

UI_SHOW_CURSOR() {
	if [ -n "$UI_CURSOR_PID" ]; then
		kill "$UI_CURSOR_PID" 2>/dev/null || true
		wait "$UI_CURSOR_PID" 2>/dev/null || true
		UI_CURSOR_PID=
	fi
	[ "$UI_COMMAND" != whiptail ] || printf '\033[?25h' >/dev/tty 2>/dev/null || true
}

UI_NOTIFY() {
	command -v notify-send >/dev/null 2>&1 || return 0
	[ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] || return 0
	case "$2" in
		0) notify-send -a 'MustardOS Builder' "$1 complete" "Finished in $UI_ELAPSED" 2>/dev/null || true ;;
		130) notify-send -a 'MustardOS Builder' "$1 cancelled" "Cleaned up after $UI_ELAPSED" 2>/dev/null || true ;;
		*) notify-send -u critical -a 'MustardOS Builder' "$1 failed" "Exit $2 after $UI_ELAPSED" 2>/dev/null || true ;;
	esac
	return 0
}

UI_LOG_FILTER() {
	(
		trap '' INT HUP TERM
		stdbuf -o0 tr '\r' '\n' | exec awk '{
			line = $0
			gsub(/\033\[[0-9;]*[A-Za-z]/, "", line)
			if (line ~ /^[ \t]*$/) {
				if (!blank && !progress) print ""
				blank = 1
				progress = 0
				fflush()
				next
			}
			blank = 0
			progress = line ~ /[0-9]+([.][0-9]+)?%/
			print strftime("%H:%M:%S") "  " line
			fflush()
		}'
	)
}

UI_LOG_SUMMARY() {
	awk '
		{ sub(/^[0-9:]+  /, "") }
		/^Specialising [^ ]+\.img$/ { release = 1 }
		/^Verified / { release = 1; built[++b] = $2 }
		/^Compressing: / { release = 1; compressed[++c] = $2 }
		/^Uploaded: / { release = 1; uploaded[++u] = $2 }
		/Upload failed after retry: / { release = 1; sub(/.*Upload failed after retry: /, ""); failed[++f] = $0 }
		END {
			if (!release) exit
			print ""
			print "Summary"
			printf "\tImages built and verified: %d\n", b
			printf "\tImages compressed: %d\n", c
			printf "\tFiles uploaded: %d\n", u
			if (f) {
				printf "\tUploads that failed after a retry: %d\n", f
				for (i = 1; i <= f; i++) printf "\t\t%s\n", failed[i]
			}
		}' "$1"
}

UI_PROGRESS_STREAM() {
	UI_PROGRESS_PID=$1
	UI_PROGRESS_LOG=$2
	UI_PROGRESS_LINES=$3
	UI_PROGRESS_WIDTH=$4
	tail -n +1 -f --pid="$UI_PROGRESS_PID" "$UI_PROGRESS_LOG" 2>/dev/null |
		awk -v max_lines="$UI_PROGRESS_LINES" -v max_width="$UI_PROGRESS_WIDTH" '
			BEGIN { percent = 0 }
			{
				line = $0
				gsub(/\r/, " ", line)
				plain = line
				sub(/^[0-9:]+  /, "", plain)
				if (match(plain, /[0-9]+([.][0-9]+)?%/)) {
					value = substr(plain, RSTART, RLENGTH - 1) + 0
					if (value >= 0 && value <= 100) percent = int(value)
				}
				if (length(line) > max_width) line = substr(line, 1, max_width - 3) "..."
				if (line == "XXX") line = "> XXX"
				if (count < max_lines) {
					lines[++count] = line
				} else {
					for (i = 1; i < max_lines; i++) lines[i] = lines[i + 1]
					lines[max_lines] = line
				}
				print "XXX"
				print percent
				print "Current Log"
				for (i = 1; i <= count; i++) print lines[i]
				print "XXX"
				fflush()
			}'
}

UI_RUN_ACTION() {
	UI_ACTION_TITLE=$1
	shift
	UI_LOG_ROOT=$RELEASE_ROOT/log
	mkdir -p "$UI_LOG_ROOT"
	UI_ACTION_LOG=$UI_LOG_ROOT/$(date '+%Y-%m-%d_%H%M%S')_$(printf '%s' "$UI_ACTION_TITLE" | tr 'A-Z ' 'a-z-' | tr -cd 'a-z0-9-').log
	ln -sfn "${UI_ACTION_LOG##*/}" "$UI_LOG_ROOT/latest.log"
	UI_ACTION_STATUS=$UI_ACTION_LOG.status
	{
		printf 'MustardOS Builder: %s\n' "$UI_ACTION_TITLE"
		printf 'Started: %s\n' "$(date)"
		printf 'Command:'
		printf ' %s' "$@"
		printf '\n\n'
	} >"$UI_ACTION_LOG"
	: >"$UI_ACTION_STATUS"

	# Ctrl+C reaches every build process through the terminal, including the elevated
	# ones, so each worker runs its own cleanup while this shell waits for it to finish
	UI_CANCELLED=0
	UI_STARTED=$(date +%s)
	trap 'UI_CANCELLED=1; UI_SHOW_CURSOR' INT HUP TERM

	# The build writes straight to the log, and the viewer only follows that file,
	# so closing or resizing the viewer can never take the build down with it
	if [ "${BUILDER_GUI_STREAM:-0}" = 1 ]; then
		(
			trap - INT HUP TERM
			if "$@"; then
				printf '0\n' >"$UI_ACTION_STATUS"
			else
				printf '%s\n' "$?" >"$UI_ACTION_STATUS"
			fi
		) </dev/null >>"$UI_ACTION_LOG" 2>&1 &
	else
		(
			trap - INT HUP TERM
			{
				if "$@"; then
					printf '0\n' >"$UI_ACTION_STATUS"
				else
					printf '%s\n' "$?" >"$UI_ACTION_STATUS"
				fi
			} 2>&1 | UI_LOG_FILTER >>"$UI_ACTION_LOG"
		) </dev/null &
	fi
	UI_ACTION_PID=$!
	UI_HIDE_CURSOR

	case "$UI_COMMAND" in
		whiptail)
			UI_SIZE
			UI_GAUGE_ROWS=$UI_ROWS
			UI_GAUGE_COLS=$UI_COLS
			[ "$UI_GAUGE_ROWS" -le 24 ] || UI_GAUGE_ROWS=24
			[ "$UI_GAUGE_COLS" -le 110 ] || UI_GAUGE_COLS=110
			UI_PROGRESS_LINES=$((UI_GAUGE_ROWS - 7))
			UI_PROGRESS_WIDTH=$((UI_GAUGE_COLS - 8))
			[ "$UI_PROGRESS_LINES" -ge 3 ] || UI_PROGRESS_LINES=3
			[ "$UI_PROGRESS_WIDTH" -ge 20 ] || UI_PROGRESS_WIDTH=20
			# whiptail sizes the gauge text box from the starting text and never grows it,
			# so pad it to the full log height or only the first line is ever shown
			UI_GAUGE_TEXT='Starting...'
			UI_GAUGE_PAD=0
			while [ "$UI_GAUGE_PAD" -lt "$UI_PROGRESS_LINES" ]; do
				UI_GAUGE_TEXT="$UI_GAUGE_TEXT\\n "
				UI_GAUGE_PAD=$((UI_GAUGE_PAD + 1))
			done
			UI_PROGRESS_STREAM "$UI_ACTION_PID" "$UI_ACTION_LOG" "$UI_PROGRESS_LINES" "$UI_PROGRESS_WIDTH" |
				whiptail --clear --title "$UI_ACTION_TITLE" --gauge "$UI_GAUGE_TEXT" "$UI_GAUGE_ROWS" "$UI_GAUGE_COLS" 0 || true
			;;
		*)
			if [ "${BUILDER_GUI_STREAM:-0}" = 1 ]; then
				tail -c +1 -f --pid="$UI_ACTION_PID" "$UI_ACTION_LOG" 2>/dev/null || true
			else
				tail -n +1 -f --pid="$UI_ACTION_PID" "$UI_ACTION_LOG" 2>/dev/null || true
			fi
			;;
	esac
	UI_SHOW_CURSOR

	if [ "$UI_CANCELLED" -eq 1 ]; then
		stty sane 2>/dev/null </dev/tty || true
		if [ "$UI_COMMAND" = terminal ]; then
			printf '\nCancelling, waiting for cleanup to finish...\n' >&2
		else
			"$UI_COMMAND" --title "$UI_ACTION_TITLE" --infobox \
				"Cancelling...\n\nWaiting for the build to unmount images and remove partial files." 8 72
		fi
	fi

	while kill -0 "$UI_ACTION_PID" 2>/dev/null; do
		wait "$UI_ACTION_PID" 2>/dev/null || true
	done
	trap - INT HUP TERM

	UI_ELAPSED=$(($(date +%s) - UI_STARTED))
	UI_ELAPSED=$(printf '%dm %02ds' "$((UI_ELAPSED / 60))" "$((UI_ELAPSED % 60))")

	UI_ACTION_RESULT=$(cat "$UI_ACTION_STATUS" 2>/dev/null)
	[ -n "$UI_ACTION_RESULT" ] || UI_ACTION_RESULT=1
	[ "$UI_CANCELLED" -eq 0 ] || UI_ACTION_RESULT=130
	rm -f "$UI_ACTION_STATUS"
	if [ "$UI_CANCELLED" -eq 1 ]; then
		printf '\nCancelled by user: %s\n' "$(date)" >>"$UI_ACTION_LOG"
	else
		UI_SUMMARY_TEMP=$(mktemp)
		UI_LOG_SUMMARY "$UI_ACTION_LOG" >"$UI_SUMMARY_TEMP"
		cat "$UI_SUMMARY_TEMP" >>"$UI_ACTION_LOG"
		rm -f "$UI_SUMMARY_TEMP"
		printf '\nFinished: %s (exit %s, took %s)\n' "$(date)" "$UI_ACTION_RESULT" "$UI_ELAPSED" >>"$UI_ACTION_LOG"
	fi
	UI_NOTIFY "$UI_ACTION_TITLE" "$UI_ACTION_RESULT"

	find "$UI_LOG_ROOT" -maxdepth 1 -type f -name '*.log' -printf '%T@ %p\n' 2>/dev/null | sort -rn |
		tail -n +"$((UI_LOG_KEEP + 1))" | while IFS= read -r UI_OLD_LOG; do
			rm -f "${UI_OLD_LOG#* }"
		done

	case "$UI_ACTION_RESULT" in
		0)
			printf '\n%s complete in %s. Log saved to %s\n' "$UI_ACTION_TITLE" "$UI_ELAPSED" "$UI_ACTION_LOG" >&2
			return 0
			;;
		130)
			UI_MESSAGE "$UI_ACTION_TITLE Cancelled" "The build was cancelled and its partial work cleaned up.

Log: $UI_ACTION_LOG"
			[ "${UI_FROM_MENU:-0}" -eq 1 ] && return 0
			return 130
			;;
		*)
			UI_TEXT_FILE "$UI_ACTION_TITLE Failed (log: $UI_ACTION_LOG)" "$UI_ACTION_LOG"
			printf '\n%s failed with exit %s after %s. Full log: %s\n' "$UI_ACTION_TITLE" "$UI_ACTION_RESULT" "$UI_ELAPSED" "$UI_ACTION_LOG" >&2
			return "$UI_ACTION_RESULT"
			;;
	esac
}

PRINT_COMMAND() {
	printf 'DRY RUN:'
	for COMMAND_ARGUMENT in "$@"; do
		printf " '%s'" "$(printf '%s' "$COMMAND_ARGUMENT" | sed "s/'/'\\\\''/g")"
	done
	printf '\n'
}

RUN_WORKER() {
	WORK_DIRECTORY=$1
	shift
	if [ "$BUILDER_DRY_RUN" -eq 1 ]; then
		PRINT_COMMAND cd "$WORK_DIRECTORY"
		PRINT_COMMAND "$@"
		return 0
	fi
	[ -d "$WORK_DIRECTORY" ] || {
		printf "Working directory not found: %s\n" "$WORK_DIRECTORY" >&2
		return 1
	}
	(
		cd "$WORK_DIRECTORY" || exit 1
		"$@"
	)
}

RUN_IMAGE_TASK() {
	set -- "$ENV_COMMAND" \
		"BUILD_OWNER=$BUILD_OWNER" \
		"BUILD_GROUP=$BUILD_GROUP" \
		"MUOS_RELEASE_ROOT=$RELEASE_ROOT" \
		"MUOS_PROJECT_CONF=$MUOS_PROJECT_CONF" \
		"MUOS_LOCAL_CONF=$MUOS_LOCAL_CONF" \
		"MUOS_REPO_ROOT=$MUOS_REPO_ROOT" \
		"MUOS_VERSION=$MUOS_VERSION" \
		"MUOS_CODENAME=$MUOS_CODENAME" \
		"MUOS_SIGNING_ROOT=$MUOS_SIGNING_ROOT" \
		"MUOS_TOOLCHAIN_ROOT=$MUOS_TOOLCHAIN_ROOT" \
		"MUOS_RELEASE_KEYS=$MUOS_SIGNING_ROOT" \
		"MUOS_SIGNING_KEY=$SIGNING_KEY" \
		"MUOS_PUBLIC_KEY=$PUBLIC_KEY" \
		"MUOS_ROUX_OUT=${MUOS_ROUX_OUT:-}" \
		"ROOTFS_SIZE=$ENV_ROOTFS_SIZE" \
		"ROOTFS_MIN_FREE=$ENV_ROOTFS_MIN_FREE" "$@"
	if [ "$BUILDER_DRY_RUN" -eq 1 ]; then
		PRINT_COMMAND "$@"
		return 0
	fi

	if [ "$(id -u)" -eq 0 ]; then
		"$@"
	elif "$SUDO_COMMAND" -n true 2>/dev/null; then
		"$SUDO_COMMAND" -n "$@"
	else
		printf 'Image tasks need root, and %s is not authorised\n' "$SUDO_COMMAND" >&2
		return 1
	fi
}

ELEVATE_PID=

# Asks for the password once, in the terminal, before an action starts, then refreshes
# the sudo login in the background so a long bulk run never sees it expire
ELEVATE_START() {
	[ "$(id -u)" -eq 0 ] && return 0
	[ "$BUILDER_DRY_RUN" -eq 1 ] && return 0
	if ! "$SUDO_COMMAND" -n true 2>/dev/null; then
		clear 2>/dev/null || true
		printf 'Building images needs root access.\n'
		"$SUDO_COMMAND" -v </dev/tty || return 1
	fi
	ELEVATE_PARENT=$$
	(
		trap - INT HUP TERM
		while kill -0 "$ELEVATE_PARENT" 2>/dev/null; do
			"$SUDO_COMMAND" -n -v 2>/dev/null || exit 0
			sleep 50
		done
	) </dev/null >/dev/null 2>&1 &
	ELEVATE_PID=$!
}

ELEVATE_STOP() {
	[ -n "$ELEVATE_PID" ] || return 0
	kill "$ELEVATE_PID" 2>/dev/null || true
	wait "$ELEVATE_PID" 2>/dev/null || true
	ELEVATE_PID=
}

VALIDATE_PATH() {
	case "$2" in
		/*) ;;
		*) printf "%s must be an absolute path: %s\n" "$1" "$2" >&2; return 1 ;;
	esac
}

VALIDATE_SETTINGS() {
	VALIDATE_PATH MUOS_REPO_ROOT "$MUOS_REPO_ROOT"
	VALIDATE_PATH MUOS_SIGNING_ROOT "$MUOS_SIGNING_ROOT"
	VALIDATE_PATH MUOS_TOOLCHAIN_ROOT "$MUOS_TOOLCHAIN_ROOT"
	for REQUIRED_REPOSITORY in frontend internal tool; do
		[ -d "$MUOS_REPO_ROOT/$REQUIRED_REPOSITORY" ] || {
			printf "Required repository not found: %s\n" "$MUOS_REPO_ROOT/$REQUIRED_REPOSITORY" >&2
			return 1
		}
	done
	case "$BUILDER_JOBS" in ''|*[!0-9]*|0) printf 'BUILDER_JOBS must be a positive number\n' >&2; return 1 ;; esac
	case "$FRONTEND_BUILD" in release|test) ;; *) printf 'FRONTEND_BUILD must be release or test\n' >&2; return 1 ;; esac
	case "$FRONTEND_DEBUG" in 0|1|2) ;; *) printf 'FRONTEND_DEBUG must be 0, 1, or 2\n' >&2; return 1 ;; esac
	case "$COMPRESS_LEVEL" in 1|2|3|4|5|6|7|8|9) ;; *) printf 'COMPRESS_LEVEL must be from 1 to 9\n' >&2; return 1 ;; esac
	case "$MUOS_VERSION" in ''|[!0-9]*|*[!A-Za-z0-9.-]*) printf 'MUOS_VERSION must start with a number and contain only letters, numbers, dots, or hyphens\n' >&2; return 1 ;; esac
	case "$MUOS_CODENAME" in ''|*[!A-Z0-9-]*) printf 'MUOS_CODENAME must contain only uppercase letters, numbers, or hyphens\n' >&2; return 1 ;; esac
}

CHECK_PREREQUISITES() {
	PREREQUISITE_MISSING=
	for PREREQUISITE in awk basename cat chmod chgrp chown cp curl cut date dd depmod dirname e2fsck env fallocate find git grep head id jq ln make md5sum mkdir mktemp mount mv openssl pkgconf pv python3 readlink rm rmdir rsync sed seq sh sha256sum sleep sort stat stdbuf strings tail tee touch tr transmission-create umount unzip xxhsum xz zip; do
		command -v "$PREREQUISITE" >/dev/null 2>&1 || PREREQUISITE_MISSING="${PREREQUISITE_MISSING}${PREREQUISITE_MISSING:+
}$PREREQUISITE"
	done
	if [ "$(id -u)" -ne 0 ] && ! command -v "$SUDO_COMMAND" >/dev/null 2>&1; then
		PREREQUISITE_MISSING="${PREREQUISITE_MISSING}${PREREQUISITE_MISSING:+
}$SUDO_COMMAND"
	fi
	[ -f "$SIGNING_KEY" ] || PREREQUISITE_MISSING="${PREREQUISITE_MISSING}${PREREQUISITE_MISSING:+
}$SIGNING_KEY"
	[ -f "$PUBLIC_KEY" ] || PREREQUISITE_MISSING="${PREREQUISITE_MISSING}${PREREQUISITE_MISSING:+
}$PUBLIC_KEY"

	if [ -n "$PREREQUISITE_MISSING" ]; then
		UI_MESSAGE 'Missing Prerequisites' "The following required tools or files were not found:\n\n$PREREQUISITE_MISSING"
		return 1
	fi
}

SAVE_SETTINGS() {
	VALIDATE_SETTINGS || return 1
	mkdir -p "$LOCAL_CONF_ROOT"
	chmod 0700 "$LOCAL_CONF_ROOT"
	SETTINGS_TEMP=$BUILDER_SETTINGS.tmp.$$
	trap 'rm -f "$SETTINGS_TEMP"' EXIT HUP INT TERM
	{
		printf '# MustardOS Builder settings.\n'
		printf "MUOS_REPO_ROOT='%s'\n" "$(printf '%s' "$MUOS_REPO_ROOT" | sed "s/'/'\\\\''/g")"
		printf "MUOS_SIGNING_ROOT='%s'\n" "$(printf '%s' "$MUOS_SIGNING_ROOT" | sed "s/'/'\\\\''/g")"
		printf "MUOS_TOOLCHAIN_ROOT='%s'\n" "$(printf '%s' "$MUOS_TOOLCHAIN_ROOT" | sed "s/'/'\\\\''/g")"
		printf "BUILDER_JOBS='%s'\n" "$BUILDER_JOBS"
		printf "FRONTEND_DEVICE='%s'\n" "$FRONTEND_DEVICE"
		printf "FRONTEND_BUILD='%s'\n" "$FRONTEND_BUILD"
		printf "FRONTEND_DEBUG='%s'\n" "$FRONTEND_DEBUG"
		printf "BUILDER_UI='%s'\n" "$BUILDER_UI"
		printf "COMPRESS_LEVEL='%s'\n" "$COMPRESS_LEVEL"
	} >"$SETTINGS_TEMP"
	chmod 0600 "$SETTINGS_TEMP"
	mv "$SETTINGS_TEMP" "$BUILDER_SETTINGS"
	trap - EXIT HUP INT TERM
}

SETUP_WIZARD() {
	UI_MESSAGE 'First Start' 'Choose where the MustardOS repositories and release signing files are centralised. These choices are stored in var/builder.conf.'
	SETUP_REPO_DEFAULT=$HOME/Repo/MustardOS
	SETUP_REPO=$(UI_INPUT 'Repository Root' 'Directory containing frontend, internal, and tool' "$SETUP_REPO_DEFAULT") || return 1
	SETUP_SIGNING=$(UI_INPUT 'Signing Root' 'Directory containing the release signing keys' "$SETUP_REPO/signing") || return 1
	SETUP_TOOLCHAIN=$(UI_INPUT 'Toolchain Root' 'Directory containing cross-compilation toolchains' "$HOME/x-tools") || return 1
	MUOS_REPO_ROOT=$SETUP_REPO
	MUOS_SIGNING_ROOT=$SETUP_SIGNING
	MUOS_TOOLCHAIN_ROOT=$SETUP_TOOLCHAIN
	SAVE_SETTINGS || return 1
	APPLY_PATHS
	UI_MESSAGE 'Setup Complete' "Builder settings were saved to:
$BUILDER_SETTINGS"
}

ENSURE_SETUP() {
	if [ -n "$MUOS_REPO_ROOT" ]; then
		VALIDATE_SETTINGS
		APPLY_PATHS
		return 0
	fi
	SETUP_WIZARD || {
		printf 'MustardOS Builder setup was not completed.\n' >&2
		return 1
	}
}

DETECT_UI
