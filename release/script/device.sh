#!/bin/sh

DEVICE_CONF_ROOT=${MUOS_PROJECT_CONF:-$(CDPATH='' cd "${SCRIPT_ROOT:-$SCRIPT_DIR}/../../config/release" && pwd)}

DEVICE_LOAD() {
	. "$DEVICE_CONF_ROOT/device/defaults.conf"
	[ ! -r "$DEVICE_CONF_ROOT/device/$1.conf" ] || . "$DEVICE_CONF_ROOT/device/$1.conf"
}

PLATFORM_FIELD() {
	sed -e 's/#.*//' "$DEVICE_CONF_ROOT/platforms.conf" | awk -F '|' -v platform="$1" -v field="$2" \
		'tolower($1) == tolower(platform) { print $field; exit }'
}

PLATFORM_OF() {
	sed -e 's/#.*//' "$DEVICE_CONF_ROOT/image.conf" | awk -F '|' -v device="$1" \
		'toupper($2) == toupper(device) { print tolower($1); exit }'
}

EMULATOR_VARIANT() {
	sed -n 's/^ROUX_EMU_VARIANT=//p' "$DEVICE_CONF_ROOT/../platform/$1.conf" 2>/dev/null
}

EMULATOR_VARIANTS() {
	for VARIANT_CONF in "$DEVICE_CONF_ROOT"/../platform/*.conf; do
		sed -n 's/^ROUX_EMU_VARIANT=//p' "$VARIANT_CONF"
	done | sort -u
}
