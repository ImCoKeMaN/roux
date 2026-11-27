#!/bin/sh
set -eu

SCRIPT_ROOT=$(CDPATH='' cd "$(dirname "$0")" && pwd)
. "$SCRIPT_ROOT/progress.sh"

MUOS_CORE_REPOSITORY=${MUOS_CORE_REPOSITORY:-MustardOS/extra}
CORE_ARCHITECTURE=${MUOS_CORE_ARCHITECTURE:-${1:-}}
CORE_PUBLIC_KEY=${MUOS_CORE_PUBLIC_KEY:-${MUOS_REPO_ROOT:?MUOS_REPO_ROOT is required}/signing/core-ed25519-public.pem}
CORE_DIR=${MUOS_RELEASE_ROOT:?MUOS_RELEASE_ROOT is required}/core

case "$CORE_ARCHITECTURE" in
	aarch64 | armhf | x86_64 | x86 | riscv64) ;;
	'') printf 'A core architecture is required\n' >&2; exit 2 ;;
	*) printf 'Unsupported core architecture: %s\n' "$CORE_ARCHITECTURE" >&2; exit 2 ;;
esac

CORE_STAGE=$(mktemp -d "$MUOS_RELEASE_ROOT/core.new.XXXXXX")

CLEAN_UP() {
	EXIT_STATUS=$?
	trap - EXIT HUP INT TERM
	[ -z "$CORE_STAGE" ] || rm -rf "$CORE_STAGE"
	exit "$EXIT_STATUS"
}

trap CLEAN_UP EXIT HUP INT TERM
for CORE_COMMAND in awk cp curl jq ln mv openssl sha256sum unzip; do
	command -v "$CORE_COMMAND" >/dev/null 2>&1 || {
		printf 'Missing required command: %s\n' "$CORE_COMMAND" >&2
		exit 1
	}
done
[ -f "$CORE_PUBLIC_KEY" ] || { printf 'Core public key is missing: %s\n' "$CORE_PUBLIC_KEY" >&2; exit 1; }

ASSET_URL() {
	printf '%s\n' "$ASSETS" | awk -v asset="$1" '
		{ count = split($0, part, "/") }
		part[count] == asset { print; exit }
	'
}

DOWNLOAD_ASSET() {
	DOWNLOAD_NAME=$1
	DOWNLOAD_TARGET=$2
	DOWNLOAD_URL=$(ASSET_URL "$DOWNLOAD_NAME")
	[ -n "$DOWNLOAD_URL" ] || {
		printf 'Release asset is missing: %s\n' "$DOWNLOAD_NAME" >&2
		return 1
	}
	curl -fL --retry 3 --retry-delay 2 --retry-all-errors -sS "$DOWNLOAD_URL" -o "$DOWNLOAD_TARGET"
}

VERIFY_SIGNATURE() {
	openssl pkeyutl -verify -pubin -inkey "$CORE_PUBLIC_KEY" -rawin \
		-in "$1" -sigfile "$2" >/dev/null
}

printf 'Reading the latest core release\n'
RELEASE_DATA=$(curl -fsSL --retry 3 --retry-delay 2 --retry-all-errors \
	"https://api.github.com/repos/$MUOS_CORE_REPOSITORY/releases/latest")
ASSETS=$(printf '%s\n' "$RELEASE_DATA" | jq -r '.assets[]?.browser_download_url // empty')

MANIFEST_NAME=core-manifest-$CORE_ARCHITECTURE.json
MANIFEST_RELEASE_NAME=$MANIFEST_NAME
if [ -z "$(ASSET_URL "$MANIFEST_RELEASE_NAME")" ] && [ "$CORE_ARCHITECTURE" = aarch64 ]; then
	MANIFEST_RELEASE_NAME=core-manifest.json
fi
MANIFEST_PATH=$CORE_STAGE/$MANIFEST_NAME
printf 'Downloading %s core manifest\n' "$CORE_ARCHITECTURE"
DOWNLOAD_ASSET "$MANIFEST_RELEASE_NAME" "$MANIFEST_PATH"
DOWNLOAD_ASSET "$MANIFEST_RELEASE_NAME.sig" "$MANIFEST_PATH.sig"
VERIFY_SIGNATURE "$MANIFEST_PATH" "$MANIFEST_PATH.sig" || {
	printf 'Core manifest signature is invalid: %s\n' "$MANIFEST_RELEASE_NAME" >&2
	exit 1
}

jq -e --arg architecture "$CORE_ARCHITECTURE" '
	type == "object" and all(to_entries[];
		(.key | type == "string") and
		(.value | type == "object") and
		.value.architecture == $architecture and
		(if .value.asset == null and .value.archive_sha256 == null then true else
			(.value.asset | type == "string") and
			(.value.asset | test("^[A-Za-z0-9._-]+$") and endswith(".muxzip")) and
			(.value.archive_sha256 | type == "string" and test("^[0-9a-fA-F]{64}$"))
		end)
	)
' "$MANIFEST_PATH" >/dev/null || {
	printf 'The %s core manifest is invalid\n' "$CORE_ARCHITECTURE" >&2
	exit 1
}

printf 'Downloading core assignment definitions\n'
DOWNLOAD_ASSET core-definitions.zip "$CORE_STAGE/core-definitions.zip"
DOWNLOAD_ASSET core-definitions.zip.sig "$CORE_STAGE/core-definitions.zip.sig"
VERIFY_SIGNATURE "$CORE_STAGE/core-definitions.zip" "$CORE_STAGE/core-definitions.zip.sig" || {
	printf 'Core definition signature is invalid\n' >&2
	exit 1
}

DEFINITIONS_LIST=$CORE_STAGE/.definition-list
unzip -Z1 "$CORE_STAGE/core-definitions.zip" >"$DEFINITIONS_LIST" || {
	printf 'The core definitions archive is invalid\n' >&2
	exit 1
}
while IFS= read -r DEFINITION_ENTRY; do
	case "$DEFINITION_ENTRY" in
		/* | *'/../'* | '../'* | *'/..' | *'//'* | '')
			printf 'Unsafe core definition archive entry: %s\n' "$DEFINITION_ENTRY" >&2
			exit 1
			;;
		core/ | core/*/) ;;
		core/*/*.json)
			DEFINITION_RELATIVE=${DEFINITION_ENTRY#core/}
			case "$DEFINITION_RELATIVE" in
				*/*/*) printf 'Unsupported core definition path: %s\n' "$DEFINITION_ENTRY" >&2; exit 1 ;;
			esac
			;;
		*)
			printf 'Unsupported core definition archive entry: %s\n' "$DEFINITION_ENTRY" >&2
			exit 1
			;;
	esac
done <"$DEFINITIONS_LIST"

DEFINITIONS_CHECK=$CORE_STAGE/.definitions
mkdir -p "$DEFINITIONS_CHECK"
unzip -qq "$CORE_STAGE/core-definitions.zip" -d "$DEFINITIONS_CHECK" || {
	printf 'The core definitions archive cannot be extracted\n' >&2
	exit 1
}
if find "$DEFINITIONS_CHECK" -type l -print -quit | grep -q .; then
	printf 'The core definitions archive contains a symbolic link\n' >&2
	exit 1
fi
DEFINITION_COUNT=0
for DEFINITION in "$DEFINITIONS_CHECK"/core/*/*.json; do
	[ -f "$DEFINITION" ] || continue
	jq -e '
		type == "object" and
		(.runtime == "libretro" or .runtime == "external" or .runtime == "pickles") and
		(.default | type == "string") and
		((if .runtime == "external" then .external else .libretro end)[.default] != null)
	' "$DEFINITION" >/dev/null || {
		printf 'Invalid core definition: %s\n' "${DEFINITION#"$DEFINITIONS_CHECK"/}" >&2
		exit 1
	}
	DEFINITION_COUNT=$((DEFINITION_COUNT + 1))
done
rm -rf "$DEFINITIONS_CHECK"
[ "$DEFINITION_COUNT" -gt 0 ] || { printf 'The core definitions archive is empty\n' >&2; exit 1; }
printf '\t%d system definitions\n' "$DEFINITION_COUNT"

CORE_LIST=$CORE_STAGE/.core-list
jq -r '
	to_entries[] |
	select(.value.asset != null and .value.archive_sha256 != null) |
	[.key, .value.asset, .value.archive_sha256] | @tsv
' "$MANIFEST_PATH" >"$CORE_LIST"
TOTAL=$(awk 'NF { count++ } END { print count + 0 }' "$CORE_LIST")
[ "$TOTAL" -gt 0 ] || { printf 'No %s core archives were found\n' "$CORE_ARCHITECTURE" >&2; exit 1; }
PRINT_PROGRESS 0 "$TOTAL" "Preparing $CORE_ARCHITECTURE core archives"

CURRENT=0
DOWNLOADED=0
REUSED=0
while IFS="$(printf '\t')" read -r MANIFEST_KEY FILE EXPECTED_SHA; do
	[ -n "$MANIFEST_KEY" ] || continue
	case "$MANIFEST_KEY" in
		*.zip) ;;
		*) printf 'Invalid core manifest key: %s\n' "$MANIFEST_KEY" >&2; exit 1 ;;
	esac
	case "$MANIFEST_KEY" in
		*/* | *'..'* | *[!A-Za-z0-9._-]*) printf 'Unsafe core manifest key: %s\n' "$MANIFEST_KEY" >&2; exit 1 ;;
	esac
	case "$FILE" in
		'' | */* | *'..'*) printf 'Unsafe core archive asset: %s\n' "$FILE" >&2; exit 1 ;;
	esac
	CORE_NAME=${MANIFEST_KEY%.zip}
	if [ "$CORE_ARCHITECTURE" = aarch64 ]; then
		EXPECTED_ASSET=Core.-.$CORE_NAME.muxzip
	else
		EXPECTED_ASSET=Core.-.$CORE_ARCHITECTURE.-.$CORE_NAME.muxzip
	fi
	[ "$FILE" = "$EXPECTED_ASSET" ] || {
		printf 'Core archive does not match %s manifest key %s: %s\n' \
			"$CORE_ARCHITECTURE" "$MANIFEST_KEY" "$FILE" >&2
		exit 1
	}

	CURRENT=$((CURRENT + 1))
	printf 'Core %d/%d: %s\n' "$CURRENT" "$TOTAL" "$MANIFEST_KEY"
	if [ -f "$CORE_DIR/$FILE" ]; then
		CURRENT_SHA=$(sha256sum "$CORE_DIR/$FILE")
		CURRENT_SHA=${CURRENT_SHA%% *}
		if [ "$CURRENT_SHA" = "$EXPECTED_SHA" ]; then
			ln "$CORE_DIR/$FILE" "$CORE_STAGE/$FILE" ||
				cp -p --reflink=auto "$CORE_DIR/$FILE" "$CORE_STAGE/$FILE"
			REUSED=$((REUSED + 1))
			printf '\tReused the verified archive\n'
			PRINT_PROGRESS "$CURRENT" "$TOTAL" "$FILE ready"
			continue
		fi
	fi

	DOWNLOAD_URL=$(ASSET_URL "$FILE")
	[ -n "$DOWNLOAD_URL" ] || { printf 'Core release asset is missing: %s\n' "$FILE" >&2; exit 1; }
	printf '\tDownloading archive\n'
	curl -fL --retry 3 --retry-delay 2 --retry-all-errors -sS "$DOWNLOAD_URL" -o "$CORE_STAGE/$FILE.part"
	printf '\tVerifying archive\n'
	DOWNLOADED_SHA=$(sha256sum "$CORE_STAGE/$FILE.part")
	DOWNLOADED_SHA=${DOWNLOADED_SHA%% *}
	[ "$DOWNLOADED_SHA" = "$EXPECTED_SHA" ] || {
		printf 'Core archive checksum differs: %s\n' "$FILE" >&2
		exit 1
	}
	unzip -tq "$CORE_STAGE/$FILE.part" >/dev/null
	mv "$CORE_STAGE/$FILE.part" "$CORE_STAGE/$FILE"
	DOWNLOADED=$((DOWNLOADED + 1))
	PRINT_PROGRESS "$CURRENT" "$TOTAL" "$FILE ready"
done <"$CORE_LIST"

printf '%s\n' "$CORE_ARCHITECTURE" >"$CORE_STAGE/architecture"
rm -f "$DEFINITIONS_LIST" "$CORE_LIST"

CORE_PREVIOUS=$MUOS_RELEASE_ROOT/core.old.$$
if [ -d "$CORE_DIR" ]; then
	mv "$CORE_DIR" "$CORE_PREVIOUS"
fi
if ! mv "$CORE_STAGE" "$CORE_DIR"; then
	[ ! -d "$CORE_PREVIOUS" ] || mv "$CORE_PREVIOUS" "$CORE_DIR"
	exit 1
fi
CORE_STAGE=
[ ! -d "$CORE_PREVIOUS" ] || rm -rf "$CORE_PREVIOUS"
trap - EXIT HUP INT TERM
printf '\n%d %s core archives prepared: %d downloaded, %d reused\n' \
	"$TOTAL" "$CORE_ARCHITECTURE" "$DOWNLOADED" "$REUSED"
printf 'Core archives and assignments installed in %s\n' "$CORE_DIR"
