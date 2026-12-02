#!/bin/sh

for CMD in find jq mv; do
	command -v "$CMD" >/dev/null 2>&1 || {
		printf "Error: Missing required command '%s'\n" "$CMD" >&2
		exit 1
	}
done

set -e

MUOS_REPO_ROOT=${MUOS_REPO_ROOT:?MUOS_REPO_ROOT is required}

LANGUAGE_FILE="$MUOS_REPO_ROOT/frontend/common/language.c"
RESULT_JSON="$MUOS_REPO_ROOT/language/mux/en.json"
ROUX_HOME=$(CDPATH='' cd "$(dirname "$0")/../.." && pwd)

LANG_JSON_TMP="$(mktemp)"
APPS_JSON_TMP="$(mktemp)"

jq -cRs '
  def collapse: gsub("\\\\\"\\s*\\\\n\\s*\\\\\""; "");
  def entries:
    match("(GENERIC_FIELD|SPECIFIC_FIELD)\\(lang->(?<section>[A-Za-z0-9_]+)(?:\\.[A-Za-z0-9_]+)*,\\s*(?<q>\"(?:[^\"\\\\]|\\\\.)*\")\\)"; "g")
    | { section: (.captures[] | select(.name=="section").string | ascii_downcase),
        text:    (.captures[] | select(.name=="q").string | fromjson) };

  collapse
  | [ entries ]
  | reduce .[] as $e ({}; .[$e.section][$e.text] = $e.text)
' "$LANGUAGE_FILE" >"$LANG_JSON_TMP" &
PID_LANG=$!

for APP_DIRECTORY in "$MUOS_REPO_ROOT/internal/share/application" "$ROUX_HOME"/files/*/application \
	"$ROUX_HOME"/output/*/pkg/*/opt/muos/share/application "$ROUX_HOME"/output/*/platform/*/pkg/*/opt/muos/share/application; do
	[ -d "$APP_DIRECTORY" ] && find "$APP_DIRECTORY" -mindepth 1 -maxdepth 1 -type d -printf '%f\n'
done | sort -u | jq -Rsc '
    split("\n")
    | map(select(length>0 and . != "application"))
    | reduce .[] as $d ({}; .muxapp[$d] = $d)
' >"$APPS_JSON_TMP" &
PID_APPS=$!

wait "$PID_LANG" "$PID_APPS"

jq -sS 'reduce .[] as $x ({}; . * $x)' "$LANG_JSON_TMP" "$APPS_JSON_TMP" >"$RESULT_JSON"

printf "Generated translations JSON: %s\n" "$RESULT_JSON"

rm -f "$LANG_JSON_TMP" "$APPS_JSON_TMP"
