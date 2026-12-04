#!/bin/sh

. "$BUILDER_ROOT/../lib/ui.sh"
UI_LOG_ROOT=$RELEASE_ROOT/log
UI_DISK_PATH=${UI_DISK_PATH:-$RELEASE_ROOT}
export UI_DISK_PATH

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
		printf "Error: working directory not found: %s\n" "$WORK_DIRECTORY" >&2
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
		"MUOS_TOOLCHAIN_ROOT=$MUOS_TOOLCHAIN_ROOT" \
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
		printf 'Error: image tasks need root, and %s is not authorised\n' "$SUDO_COMMAND" >&2
		return 1
	fi
}

ELEVATE_PID=

# Asks for the password once, in the terminal, before an action starts, then refreshes
# the sudo login in the background so a long run never sees it expire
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
		*) printf "Error: %s must be an absolute path: %s\n" "$1" "$2" >&2; return 1 ;;
	esac
}

VALIDATE_SETTINGS() {
	VALIDATE_PATH MUOS_REPO_ROOT "$MUOS_REPO_ROOT"
	VALIDATE_PATH MUOS_TOOLCHAIN_ROOT "$MUOS_TOOLCHAIN_ROOT"
	for REQUIRED_REPOSITORY in frontend internal tool; do
		[ -d "$MUOS_REPO_ROOT/$REQUIRED_REPOSITORY" ] || {
			printf "Error: required repository not found: %s\n" "$MUOS_REPO_ROOT/$REQUIRED_REPOSITORY" >&2
			return 1
		}
	done
	case "$BUILDER_JOBS" in ''|*[!0-9]*|0) printf 'Error: BUILDER_JOBS must be a positive number\n' >&2; return 1 ;; esac
	case "$FRONTEND_BUILD" in release|test) ;; *) printf 'Error: FRONTEND_BUILD must be release or test\n' >&2; return 1 ;; esac
	case "$FRONTEND_DEBUG" in 0|1|2) ;; *) printf 'Error: FRONTEND_DEBUG must be 0, 1, or 2\n' >&2; return 1 ;; esac
	case "$COMPRESS_LEVEL" in 1|2|3|4|5|6|7|8|9) ;; *) printf 'Error: COMPRESS_LEVEL must be from 1 to 9\n' >&2; return 1 ;; esac
	case "$MUOS_VERSION" in ''|[!0-9]*|*[!A-Za-z0-9.-]*) printf 'Error: MUOS_VERSION must start with a number and contain only letters, numbers, dots, or hyphens\n' >&2; return 1 ;; esac
	case "$MUOS_CODENAME" in ''|*[!A-Z0-9-]*) printf 'Error: MUOS_CODENAME must contain only uppercase letters, numbers, or hyphens\n' >&2; return 1 ;; esac
}

CHECK_PREREQUISITES() {
	PREREQUISITE_MISSING=
	for PREREQUISITE in awk basename cat chmod chgrp chown cp curl cut date dd depmod dirname e2fsck env fallocate find git grep head id jq ln make md5sum mkdir mktemp mount mv openssl pkgconf pv python3 readlink rm rmdir rsync sed seq sh sha256sum sleep sort stat strings tail tee touch tr transmission-create umount unzip xz zip; do
		command -v "$PREREQUISITE" >/dev/null 2>&1 || PREREQUISITE_MISSING="${PREREQUISITE_MISSING}${PREREQUISITE_MISSING:+
}$PREREQUISITE"
	done
	if [ "$(id -u)" -ne 0 ] && ! command -v "$SUDO_COMMAND" >/dev/null 2>&1; then
		PREREQUISITE_MISSING="${PREREQUISITE_MISSING}${PREREQUISITE_MISSING:+
}$SUDO_COMMAND"
	fi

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
		printf "MUOS_TOOLCHAIN_ROOT='%s'\n" "$(printf '%s' "$MUOS_TOOLCHAIN_ROOT" | sed "s/'/'\\\\''/g")"
		printf "BUILDER_JOBS='%s'\n" "$BUILDER_JOBS"
		printf "FRONTEND_DEVICE='%s'\n" "$FRONTEND_DEVICE"
		printf "FRONTEND_BUILD='%s'\n" "$FRONTEND_BUILD"
		printf "FRONTEND_DEBUG='%s'\n" "$FRONTEND_DEBUG"
		printf "COMPRESS_LEVEL='%s'\n" "$COMPRESS_LEVEL"
	} >"$SETTINGS_TEMP"
	chmod 0600 "$SETTINGS_TEMP"
	mv "$SETTINGS_TEMP" "$BUILDER_SETTINGS"
	trap - EXIT HUP INT TERM
}

SETUP_WIZARD() {
	UI_MESSAGE 'First Start' 'Choose where the MustardOS repositories are located. These choices are stored in var/builder.conf.'
	SETUP_REPO_DEFAULT=$HOME/Repo/MustardOS
	SETUP_REPO=$(UI_INPUT 'Repository Root' 'Directory containing frontend, internal, and tool' "$SETUP_REPO_DEFAULT") || return 1
	SETUP_TOOLCHAIN=$(UI_INPUT 'Toolchain Root' 'Directory containing cross-compilation toolchains' "$HOME/x-tools") || return 1
	MUOS_REPO_ROOT=$SETUP_REPO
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
		printf 'Error: MustardOS Builder setup was not completed\n' >&2
		return 1
	}
}
