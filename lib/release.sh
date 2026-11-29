#!/bin/sh

ROUX_RELEASE_DATA="rootfs core update"
ROUX_RELEASE_OUTPUT="device compress torrent log"

ROUX_PREPARE_WORKSPACE() {
	for ROUX_WS_DIR in $ROUX_RELEASE_DATA $ROUX_RELEASE_OUTPUT var; do
		mkdir -p "$ROUX_WORKSPACE/$ROUX_WS_DIR"
	done
	ROUX_SYNC_IMAGES
}

ROUX_LEGACY_NAME() {
	case "$1" in
		update) printf 'UPDATE' ;;
		*) printf '.%s' "$1" ;;
	esac
}

ROUX_WORKSPACE_INIT() {
	ROUX_WI_SOURCE=$1
	[ -d "$ROUX_WI_SOURCE/var" ] || [ -d "$ROUX_WI_SOURCE/.var" ] || ROUX_DIE "$ROUX_WI_SOURCE is not a release folder (no var or .var)"
	ROUX_WI_SOURCE=$(CDPATH='' cd -- "$ROUX_WI_SOURCE" && pwd)
	[ "$ROUX_WI_SOURCE" != "$ROUX_WORKSPACE" ] || ROUX_DIE "The source is the workspace itself"

	mkdir -p "$ROUX_WORKSPACE"
	for ROUX_WI_ITEM in $ROUX_RELEASE_DATA; do
		if [ -e "$ROUX_WORKSPACE/$ROUX_WI_ITEM" ] && [ -n "$(ls -A "$ROUX_WORKSPACE/$ROUX_WI_ITEM")" ]; then
			ROUX_LOG "Keeping the workspace's own $ROUX_WI_ITEM"
			continue
		fi
		ROUX_WI_FROM=$ROUX_WI_SOURCE/$ROUX_WI_ITEM
		[ -e "$ROUX_WI_FROM" ] || ROUX_WI_FROM=$ROUX_WI_SOURCE/$(ROUX_LEGACY_NAME "$ROUX_WI_ITEM")
		[ -e "$ROUX_WI_FROM" ] || continue
		ROUX_LOG "Copying $ROUX_WI_ITEM"
		mkdir -p "$ROUX_WORKSPACE/$ROUX_WI_ITEM"
		cp -a --reflink=auto "$ROUX_WI_FROM/." "$ROUX_WORKSPACE/$ROUX_WI_ITEM/"
	done
	for ROUX_WI_ITEM in $ROUX_RELEASE_OUTPUT; do
		mkdir -p "$ROUX_WORKSPACE/$ROUX_WI_ITEM"
	done
	rm -f "$ROUX_WORKSPACE/update/opt/update.sh"

	ROUX_WI_VAR=$ROUX_WI_SOURCE/var
	[ -d "$ROUX_WI_VAR" ] || ROUX_WI_VAR=$ROUX_WI_SOURCE/.var
	mkdir -p "$ROUX_ROOT/config/release" "$ROUX_ROOT/config/local"
	chmod 700 "$ROUX_ROOT/config/local"
	for ROUX_WI_ITEM in release.conf image.conf core-download-only tracker.txt; do
		[ ! -e "$ROUX_ROOT/config/release/$ROUX_WI_ITEM" ] || continue
		[ ! -r "$ROUX_WI_VAR/$ROUX_WI_ITEM" ] || install -m 644 "$ROUX_WI_VAR/$ROUX_WI_ITEM" "$ROUX_ROOT/config/release/$ROUX_WI_ITEM"
	done
	for ROUX_WI_ITEM in builder.conf gofile.conf mega.conf; do
		[ ! -e "$ROUX_ROOT/config/local/$ROUX_WI_ITEM" ] || continue
		[ ! -r "$ROUX_WI_VAR/$ROUX_WI_ITEM" ] || install -m 600 "$ROUX_WI_VAR/$ROUX_WI_ITEM" "$ROUX_ROOT/config/local/$ROUX_WI_ITEM"
	done
	mkdir -p "$ROUX_WORKSPACE/var"
	ROUX_SYNC_IMAGES
	[ -e "$ROUX_WORKSPACE/var/build.id" ] || [ ! -r "$ROUX_WI_VAR/build.id" ] || cp -p "$ROUX_WI_VAR/build.id" "$ROUX_WORKSPACE/var/build.id"
	ROUX_LOG "Workspace ready at $ROUX_WORKSPACE"
}

ROUX_RELEASE() {
	[ -r "$ROUX_ROOT/config/release/release.conf" ] || ROUX_DIE "No release settings in config/release"
	ROUX_PREPARE_WORKSPACE
	ROUX_RL_REPO=$(sed -n "s/^MUOS_REPO_ROOT='\(.*\)'$/\1/p" "$ROUX_ROOT/config/local/builder.conf" 2>/dev/null || :)
	if [ -n "$ROUX_REPO_ROOT" ] && [ -n "$ROUX_RL_REPO" ] && [ "$ROUX_RL_REPO" != "$ROUX_REPO_ROOT" ]; then
		ROUX_LOG "The workspace builds from $ROUX_RL_REPO, not ROUX_REPO_ROOT ($ROUX_REPO_ROOT)"
	fi
	[ -n "$ROUX_RL_REPO" ] || export MUOS_REPO_ROOT="${MUOS_REPO_ROOT:-$ROUX_REPO_ROOT}"
	case "${ROUX_RELEASE_TOOLCHAIN:-roux}" in
		roux)
			[ -x "$ROUX_TOOLCHAIN/bin/$ROUX_TARGET-gcc" ] ||
				ROUX_DIE "The release builds the frontend with the Roux toolchain, so run ./roux toolchain first, or set ROUX_RELEASE_TOOLCHAIN=builder"
			MUOS_TOOLCHAIN_ROOT=$ROUX_OUT
			XDIR=toolchain
			export MUOS_TOOLCHAIN_ROOT XDIR
			ROUX_LOG "The frontend builds with the Roux toolchain ($ROUX_TARGET)"
			;;
		builder) ;;
		*) ROUX_DIE "ROUX_RELEASE_TOOLCHAIN must be roux or builder" ;;
	esac
	MUOS_ROUX_OUT=$ROUX_OUT
	export MUOS_ROUX_OUT
	MUOS_RELEASE_ROOT=$ROUX_WORKSPACE exec sh "$ROUX_ROOT/release/build.sh" "$@"
}

ROUX_CORES() (
	mkdir -p "$ROUX_WORKSPACE"
	BUILDER_ROOT=$ROUX_ROOT/release
	SCRIPT_ROOT=$BUILDER_ROOT/script
	MUOS_RELEASE_ROOT=$ROUX_WORKSPACE
	. "$SCRIPT_ROOT/config.sh"
	MUOS_REPO_ROOT=${MUOS_REPO_ROOT:-$ROUX_REPO_ROOT}
	APPLY_PATHS
	. "$SCRIPT_ROOT/common.sh"
	. "$SCRIPT_ROOT/action.sh"
	PREPARE_BASE_CORES "$1"
)

ROUX_REPOS() {
	[ -n "$ROUX_REPO_ROOT" ] || ROUX_DIE "Set ROUX_REPO_ROOT in config/local.conf to the folder holding the MustardOS repositories"
	mkdir -p "$ROUX_REPO_ROOT"
	sed -e 's/#.*//' "$ROUX_ROOT/config/repos.list" | while read -r ROUX_RP_NAME ROUX_RP_URL; do
		[ -n "$ROUX_RP_NAME" ] || continue
		ROUX_RP_DIR=$ROUX_REPO_ROOT/$ROUX_RP_NAME
		if [ ! -d "$ROUX_RP_DIR/.git" ]; then
			ROUX_LOG "Cloning $ROUX_RP_NAME"
			git clone "$ROUX_RP_URL" "$ROUX_RP_DIR"
		elif [ -n "$(git -C "$ROUX_RP_DIR" status --porcelain)" ]; then
			ROUX_LOG "Leaving $ROUX_RP_NAME alone, it has uncommitted changes"
		else
			ROUX_LOG "Updating $ROUX_RP_NAME"
			git -C "$ROUX_RP_DIR" pull --ff-only
		fi
	done
}

ROUX_SYNC_IMAGES() (
	ROUX_SI_RECORD=$ROUX_WORKSPACE/var/images.sha256
	mkdir -p "$ROUX_WORKSPACE/var" "$ROUX_WORKSPACE/base" "$ROUX_WORKSPACE/user"
	exec 9>"$ROUX_WORKSPACE/var/images.lock"
	flock -x 9
	touch "$ROUX_SI_RECORD"
	for ROUX_SI_FILE in "$ROUX_ROOT"/images/base/*.img.xz "$ROUX_ROOT"/images/user/*.img.xz; do
		[ -f "$ROUX_SI_FILE" ] || continue
		ROUX_SI_GROUP=$(basename "$(dirname "$ROUX_SI_FILE")")
		ROUX_SI_NAME=$(basename "$ROUX_SI_FILE" .xz)
		ROUX_SI_TARGET=$ROUX_WORKSPACE/$ROUX_SI_GROUP/$ROUX_SI_NAME
		ROUX_SI_SUM=$(sha256sum "$ROUX_SI_FILE" | cut -d ' ' -f 1)
		if [ -f "$ROUX_SI_TARGET" ] && grep -qx "$ROUX_SI_SUM  $ROUX_SI_GROUP/$ROUX_SI_NAME" "$ROUX_SI_RECORD"; then
			continue
		fi
		ROUX_LOG "Unpacking $ROUX_SI_GROUP/$ROUX_SI_NAME"
		xz -dc "$ROUX_SI_FILE" >"$ROUX_SI_TARGET.new" || { rm -f "$ROUX_SI_TARGET.new"; return 1; }
		mv -f "$ROUX_SI_TARGET.new" "$ROUX_SI_TARGET"
		grep -vx ".*  $ROUX_SI_GROUP/$ROUX_SI_NAME" "$ROUX_SI_RECORD" >"$ROUX_SI_RECORD.new" || :
		printf '%s  %s\n' "$ROUX_SI_SUM" "$ROUX_SI_GROUP/$ROUX_SI_NAME" >>"$ROUX_SI_RECORD.new"
		mv -f "$ROUX_SI_RECORD.new" "$ROUX_SI_RECORD"
	done
)

ROUX_EXPORT_IMAGES() {
	ROUX_EI_WANT=${1:-all}
	mkdir -p "$ROUX_ROOT/images/base" "$ROUX_ROOT/images/user"
	for ROUX_EI_IMAGE in "$ROUX_WORKSPACE"/base/*.img "$ROUX_WORKSPACE"/user/*.img; do
		[ -f "$ROUX_EI_IMAGE" ] || continue
		ROUX_EI_NAME=$(basename "$ROUX_EI_IMAGE" .img)
		[ "$ROUX_EI_WANT" = all ] || [ "$ROUX_EI_WANT" = "$ROUX_EI_NAME" ] || continue
		ROUX_EI_GROUP=$(basename "$(dirname "$ROUX_EI_IMAGE")")
		ROUX_EI_OUT=$ROUX_ROOT/images/$ROUX_EI_GROUP/$ROUX_EI_NAME.img.xz
		ROUX_LOG "Packing $ROUX_EI_GROUP/$ROUX_EI_NAME.img"
		xz -9e -T1 -c "$ROUX_EI_IMAGE" >"$ROUX_EI_OUT.new"
		mv -f "$ROUX_EI_OUT.new" "$ROUX_EI_OUT"
		[ "$(stat -c %s "$ROUX_EI_OUT")" -lt 100000000 ] || ROUX_LOG "Warning: $ROUX_EI_OUT is over GitHub's 100MB file limit"
		ROUX_EI_SUM=$(sha256sum "$ROUX_EI_OUT" | cut -d ' ' -f 1)
		ROUX_EI_RECORD=$ROUX_WORKSPACE/var/images.sha256
		touch "$ROUX_EI_RECORD"
		grep -vx ".*  $ROUX_EI_GROUP/$ROUX_EI_NAME.img" "$ROUX_EI_RECORD" >"$ROUX_EI_RECORD.new" || :
		printf '%s  %s\n' "$ROUX_EI_SUM" "$ROUX_EI_GROUP/$ROUX_EI_NAME.img" >>"$ROUX_EI_RECORD.new"
		mv -f "$ROUX_EI_RECORD.new" "$ROUX_EI_RECORD"
	done
}
