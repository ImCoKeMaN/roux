#!/bin/sh

LAYERS_ENTER() {
	LAYERS_AT=$1
	LAYERS_LOWER=$2
	shift 2
	# shellcheck disable=SC2016
	unshare --user --map-root-user --mount sh -eu -c '
		at=$1 lower=$2 user=$3 group=$4
		shift 4
		mount -t overlay overlay -o "userxattr,lowerdir=$lower,upperdir=$at/changes,workdir=$at/work" "$at/tree"
		case "$lower" in *:*) mount -t overlay overlay -o "ro,userxattr,lowerdir=$lower" "$at/system" ;; esac
		exec unshare --user --map-user="$user" --map-group="$group" "$@"
	' sh "$LAYERS_AT" "$LAYERS_LOWER" "$(id -u)" "$(id -g)" "$@"
}

LAYERS_REMOVE() {
	[ ! -d "$1/work/work" ] || chmod 700 "$1/work/work" 2>/dev/null || :
	rm -rf "$1"
}

LAYERS_FOLDERS() {
	mkdir -p "$1/changes" "$1/work" "$1/tree" "$1/system"
}

LAYERS_WORK() {
	[ "${ROUX_SHARE_SYSTEM:-yes}" = yes ] || return 1
	case "$1$MUSTARDOS_TREE$WORKSPACE" in *[:,\\]*) return 1 ;; esac
	LAYERS_FOLDERS "$1/try"
	mkdir -p "$1/try/lower/folder"
	: >"$1/try/lower/folder/file"
	# shellcheck disable=SC2016
	if LAYERS_ENTER "$1/try" "$1/try/lower" sh -eu -c '
		cd "$1"
		rm -rf folder
		mkdir folder
		[ ! -e folder/file ]
		: >folder/other
	' sh "$1/try/tree" 2>/dev/null; then
		LAYERS_REMOVE "$1/try"
		return 0
	fi
	LAYERS_REMOVE "$1/try"
	printf '\t- Linux does not allow layers here, so the system is copied\n'
	return 1
}

LAYERS_READY() {
	[ -f "$LAYER/made" ] && [ -d "$LAYER/changes" ] && [ "$(cat "$LAYER/made")" = "$1 $(python3 -I "$ROUX_ROOT/lib/image/layer.py" result "$LAYER/changes")" ]
}

LAYERS_MAKE() {
	LAYERS_REMOVE "$LAYER" && LAYERS_REMOVE "$LAYER.new" && LAYERS_FOLDERS "$LAYER.new" &&
		LAYERS_ENTER "$LAYER.new" "$MUSTARDOS_TREE" sh "$ROUX_ROOT/lib/image/system-layer.sh" "$LAYER.new" "$ROOTFS_PLATFORM" &&
		chmod 700 "$LAYER.new/work/work" && rm -rf "$LAYER.new/work" "$LAYER.new/tree" "$LAYER.new/system" &&
		LAYERS_MADE=$(python3 -I "$ROUX_ROOT/lib/image/layer.py" result "$LAYER.new/changes") &&
		printf '%s %s\n' "$LAYERS_KEY" "$LAYERS_MADE" >"$LAYER.new/made" && mv -T "$LAYER.new" "$LAYER"
}

LAYERS_PLATFORM() {
	LAYERS_STORE=$WORKSPACE/shared/layers
	LAYER=$LAYERS_STORE/$ROOTFS_PLATFORM-${ROUX_IMAGE_COOKBOOK:?}
	mkdir -p "$LAYERS_STORE"
	LAYERS_KEY=$(python3 -I "$ROUX_ROOT/lib/image/layer.py" key "$MUSTARDOS_TREE" "$INTERNAL_REPO" "${ROUX_OUT_ROOT:-${MUOS_ROUX_OUT%/*}}" \
		"$ROOTFS_PLATFORM" "$ROUX_IMAGE_COOKBOOK" "${ROUX_IMAGE_LIB32:-}" "${ROUX_IMAGE_LIBPACK:-yes}") || return 1
	exec 9>>"$LAYER.lock"
	flock -s 9
	if ! LAYERS_READY "$LAYERS_KEY"; then
		flock -u 9
		flock -x 9
		if ! LAYERS_READY "$LAYERS_KEY"; then
			printf '\t- Preparing the %s system for every image that uses it\n' "$ROOTFS_PLATFORM"
			LAYERS_MAKE || {
				LAYERS_REMOVE "$LAYER.new"
				exec 9>&-
				return 1
			}
		fi
		flock -s 9
	fi
	touch "$LAYER/made"
}

LAYERS_TIDY() {
	for LAYERS_OLD in $(find "$WORKSPACE/shared/layers" -mindepth 2 -maxdepth 2 -name made -mtime "+${ROUX_BLOCK_DAYS:-14}"); do
		LAYERS_OLD=${LAYERS_OLD%/made}
		flock -n -x "$LAYERS_OLD.lock" rm -rf "$LAYERS_OLD" || :
	done
	[ ! -d "$WORKSPACE/shared/userdata" ] || flock -n -x "$WORKSPACE/shared/userdata.lock" \
		find "$WORKSPACE/shared/userdata" -mindepth 1 -maxdepth 1 -type d -mtime "+${ROUX_BLOCK_DAYS:-14}" -exec rm -rf {} + || :
}
