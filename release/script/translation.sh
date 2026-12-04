#!/bin/sh

for CMD in git mv; do
	if ! command -v "$CMD" >/dev/null 2>&1; then
		printf "Error: the %s command is missing\n" "$CMD" >&2
		exit 1
	fi
done

CURR_DIR=$(pwd)

MUOS_REPO_ROOT=${MUOS_REPO_ROOT:?MUOS_REPO_ROOT is required}
INTERNAL_REPO=$MUOS_REPO_ROOT/internal
LANGUAGE_REPO=$MUOS_REPO_ROOT/language

TR_RENAME() {
	TR_DEST="$INTERNAL_REPO/share/language/$2"
	printf '\t- Updating %s to %s\n' "$1" "$TR_DEST"
	cp "$1" "$TR_DEST" || printf 'Error: could not copy %s\n' "$1" >&2
}

printf '\033[1;33m>>>\033[0m Updating languages\n'

cd "$LANGUAGE_REPO" || {
	printf "Error: the language repository is missing (%s)\n" "$LANGUAGE_REPO" >&2
	exit 1
}

printf '\t- From the %s repository\n' "$REPO_LANGUAGE"
git pull

cd "mux" || {
	printf "Error: the muX languages are missing (%s)\n" "$LANGUAGE_REPO/mux" >&2
	exit 1
}

# Read the mappings from the file and call TR_RENAME for each entry
while IFS=":" read -r WL_SOURCE FULL_NAME; do
	[ -z "$WL_SOURCE" ] && continue
	TR_RENAME "${WL_SOURCE}.json" "${FULL_NAME}.json"
done <"$LANGUAGE_REPO/tr_map.txt"

cd "$CURR_DIR" || exit

printf '\033[1;32m✓\033[0m Languages updated\n'
