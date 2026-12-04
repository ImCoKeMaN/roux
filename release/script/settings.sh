#!/bin/sh

SETTINGS_KEYS="ROOTFS_SIZE ROOTFS_MIN_FREE COMPRESS_LEVEL RELEASE_ASSET_LIMIT"

LOAD_SETTINGS() {
	for SETTINGS_KEY in $SETTINGS_KEYS; do
		eval "SETTINGS_ENV_$SETTINGS_KEY=\${$SETTINGS_KEY:-}"
	done
	SETTINGS_PROJECT=$(dirname "${MUOS_PROJECT_CONF:?MUOS_PROJECT_CONF is required}")/settings.conf
	for SETTINGS_FILE in "$SETTINGS_PROJECT" "${MUOS_LOCAL_CONF:-}/settings.conf"; do
		# shellcheck source=/dev/null
		[ ! -r "$SETTINGS_FILE" ] || . "$SETTINGS_FILE"
	done
	for SETTINGS_KEY in $SETTINGS_KEYS; do
		eval "[ -z \"\$SETTINGS_ENV_$SETTINGS_KEY\" ] || $SETTINGS_KEY=\$SETTINGS_ENV_$SETTINGS_KEY"
	done
}

PLATFORM_SETTING() {
	PLATFORM_SETTING_NAME=$1_$(printf '%s' "$2" | tr '[:lower:]-' '[:upper:]_')
	eval "PLATFORM_SETTING_VALUE=\${$PLATFORM_SETTING_NAME:-\${$1:-}}"
	case "$PLATFORM_SETTING_VALUE" in
		'' | *[!0-9]*) printf 'Error: %s for %s must be a whole number, not "%s"\n' "$1" "$2" "$PLATFORM_SETTING_VALUE" >&2; return 1 ;;
	esac
	printf '%s' "$PLATFORM_SETTING_VALUE"
}
