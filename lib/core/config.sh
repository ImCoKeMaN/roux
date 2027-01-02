#!/bin/sh

ROUX_READ_SETTINGS() {
	for ROUX_CF_FILE in "$1/config/local.conf" "$1/config/settings.conf"; do
		[ -r "$ROUX_CF_FILE" ] || continue
		while IFS= read -r ROUX_CF_LINE || [ -n "$ROUX_CF_LINE" ]; do
			case "$ROUX_CF_LINE" in [A-Z]*=*) ;; *) continue ;; esac
			ROUX_CF_KEY=${ROUX_CF_LINE%%=*}
			case "$ROUX_CF_KEY" in *[!A-Z0-9_]*) continue ;; esac
			eval "ROUX_CF_NOW=\${$ROUX_CF_KEY:-}"
			[ -z "$ROUX_CF_NOW" ] || continue
			ROUX_CF_VALUE=${ROUX_CF_LINE#*=}
			case "$ROUX_CF_VALUE" in
				*[\'\"\$]*) eval "$ROUX_CF_KEY=$ROUX_CF_VALUE" ;;
				*)
					ROUX_CF_VALUE=${ROUX_CF_VALUE%% #*}
					ROUX_CF_VALUE=${ROUX_CF_VALUE%"${ROUX_CF_VALUE##*[! 	]}"}
					eval "$ROUX_CF_KEY=\$ROUX_CF_VALUE"
					;;
			esac
		done <"$ROUX_CF_FILE"
	done
}

ROUX_SAVE_SETTING() {
	ROUX_SV_FILE=$1/config/local.conf
	case "$3" in
		*[\'\"\$\#]* | *' ' | ' '*) ROUX_SV_VALUE="'$(printf '%s' "$3" | sed "s/'/'\\\\''/g")'" ;;
		*) ROUX_SV_VALUE=$3 ;;
	esac
	touch "$ROUX_SV_FILE"
	if {
		{ grep -v "^$2=" "$ROUX_SV_FILE" || [ $? -eq 1 ]; } && { [ -z "$3" ] || printf '%s=%s\n' "$2" "$ROUX_SV_VALUE"; }
	} >"$ROUX_SV_FILE.new" && { [ -z "$3" ] || grep -qxF -e "$2=$ROUX_SV_VALUE" "$ROUX_SV_FILE.new"; }; then
		mv -f "$ROUX_SV_FILE.new" "$ROUX_SV_FILE"
	else
		rm -f "$ROUX_SV_FILE.new"
		printf 'Could not save %s in %s, so your settings are as they were. Is the disk full?\n' "$2" "$ROUX_SV_FILE" >&2
		return 1
	fi
}

ROUX_JOIN_OLD_SETTINGS() {
	ROUX_JO_LOCAL=$1/config/local.conf
	if [ -f "$ROUX_JO_LOCAL" ] && grep -qE '^([[:space:]]+|export[[:space:]]+)+[A-Z][A-Z0-9_]*=|^[A-Z0-9_]*=\$\{[A-Z0-9_]*:-'"'" "$ROUX_JO_LOCAL"; then
		if sed -E -e 's/^[[:space:]]*(export[[:space:]]+)?([A-Z][A-Z0-9_]*=)/\2/' \
			-e "s/^([A-Z0-9_]*)=\\\$\{\1:-'([^'\"\$#]*)'\}\$/\1=\2/" "$ROUX_JO_LOCAL" >"$ROUX_JO_LOCAL.new"; then
			mv -f "$ROUX_JO_LOCAL.new" "$ROUX_JO_LOCAL"
		else
			rm -f "$ROUX_JO_LOCAL.new"
		fi
	fi
	[ -d "$1/config/local" ] || return 0
	mkdir -p "$1/.state"
	[ ! -f "$1/config/local/.roux-root" ] || mv -f "$1/config/local/.roux-root" "$1/.state/root"
	for ROUX_JO_NAME in settings.conf builder.conf; do
		ROUX_JO_FILE=$1/config/local/$ROUX_JO_NAME
		[ -f "$ROUX_JO_FILE" ] || continue
		touch "$ROUX_JO_LOCAL"
		ROUX_JO_ADD=$(sed -nE 's/^[[:space:]]*(export[[:space:]]+)?([A-Z][A-Z0-9_]*=)/\2/p' "$ROUX_JO_FILE" | while IFS= read -r ROUX_JO_LINE; do
			grep -q "^${ROUX_JO_LINE%%=*}=" "$ROUX_JO_LOCAL" || printf '%s\n' "$ROUX_JO_LINE"
		done)
		if [ -z "$ROUX_JO_ADD" ]; then
			mkdir -p "$1/.state/old-settings"
			mv -f "$ROUX_JO_FILE" "$1/.state/old-settings/$ROUX_JO_NAME"
		elif { { grep '' "$ROUX_JO_LOCAL" || [ $? -eq 1 ]; } && printf '%s\n' "$ROUX_JO_ADD"; } >"$ROUX_JO_LOCAL.new" &&
			[ "$(tail -n 1 "$ROUX_JO_LOCAL.new")" = "$(printf '%s\n' "$ROUX_JO_ADD" | tail -n 1)" ]; then
			mv -f "$ROUX_JO_LOCAL.new" "$ROUX_JO_LOCAL"
			mkdir -p "$1/.state/old-settings"
			mv -f "$ROUX_JO_FILE" "$1/.state/old-settings/$ROUX_JO_NAME"
		else
			rm -f "$ROUX_JO_LOCAL.new"
			printf 'Could not add your settings in %s to %s, so they stay where they are. Is the disk full?\n' "$ROUX_JO_FILE" "$ROUX_JO_LOCAL" >&2
		fi
	done
	rm -f "$1/config/local/.python-checked" "$1/config/local/.gitkeep"
	rmdir "$1/config/local" 2>/dev/null || :
}

ROUX_FIND_OLD_FOLDERS() {
	if [ -d "$1/cookbooks" ]; then
		find "$1/cookbooks" -type f | while IFS= read -r ROUX_OF_FILE; do
			ROUX_OF_TO=$1/packages/${ROUX_OF_FILE#"$1/"}
			[ ! -e "$ROUX_OF_TO" ] || continue
			mkdir -p "${ROUX_OF_TO%/*}" && mv "$ROUX_OF_FILE" "$ROUX_OF_TO" &&
				printf 'Moved your %s to packages/%s, where Roux reads cookbooks now\n' "${ROUX_OF_FILE#"$1/"}" "${ROUX_OF_FILE#"$1/"}"
		done
		find "$1/cookbooks" -depth -type d -empty -exec rmdir {} \;
	fi
	[ ! -f "$1/.state/old-folders" ] || return 0
	for ROUX_OF_NAME in recipes:packages/recipes patches:packages/patches files:packages/files sets:packages/sets config/release/device:device; do
		[ -n "$(find "$1/${ROUX_OF_NAME%%:*}" -type f 2>/dev/null | head -n 1)" ] || continue
		printf 'Your own files in %s are no longer read, as Roux uses %s now. Move the ones you still need\n' "${ROUX_OF_NAME%%:*}" "${ROUX_OF_NAME#*:}"
	done
	mkdir -p "$1/.state" && : >"$1/.state/old-folders"
}
