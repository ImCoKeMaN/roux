#!/bin/sh

ROUX_STAMP_CURRENT() {
	[ -z "${REPO:-}" ] || return 1
	[ -r "$STAMP" ] || return 1
	[ "$(cat "$STAMP")" = "$(ROUX_RECIPE_HASH)" ] || return 1
	for ROUX_SC_DEP in $DEPENDS $HOST_DEPENDS $EXTRA; do
		ROUX_SC_DEP=${ROUX_SC_DEP%%@*}
		[ ! "$(ROUX_STAMP_OF "$ROUX_SC_DEP")" -nt "$STAMP" ] || return 1
	done
	return 0
}

ROUX_PREPARE_SOURCE() {
	if [ -n "${REPO:-}" ]; then
		[ -n "$ROUX_REPO_ROOT" ] || ROUX_DIE "$NAME builds from the $REPO repository, so set ROUX_REPO_ROOT in config/local.conf"
		[ -d "$SRC" ] || ROUX_DIE "$NAME needs the $REPO repository at $SRC, so run ./roux repos"
		[ -z "$(ROUX_PATCHES)" ] || ROUX_DIE "$NAME builds from the $REPO repository, which Roux never patches"
		mkdir -p "$BLD"
		rm -rf "$OBJ"
		return 0
	fi
	[ ! -d "$BLD" ] || chmod -R u+w "$BLD"
	rm -rf "$BLD"
	mkdir -p "$BLD"
	[ -z "$FILE" ] || ROUX_EXTRACT "$ROUX_SOURCES/$FILE" "$SRC"
	mkdir -p "$SRC"

	for ROUX_PS_EXTRA in $EXTRA; do
		ROUX_PS_DEST=$SRC/${ROUX_PS_EXTRA#*@}
		ROUX_PS_EXTRA=${ROUX_PS_EXTRA%%@*}
		mkdir -p "$(dirname "$ROUX_PS_DEST")"
		(
			ROUX_LOAD_RECIPE "$ROUX_PS_EXTRA"
			ROUX_FETCH
			ROUX_EXTRACT "$ROUX_SOURCES/$FILE" "$ROUX_PS_DEST"
		)
	done

	ROUX_PATCHES | while read -r ROUX_PS_PATCH; do
		printf 'Applying %s\n' "${ROUX_PS_PATCH#"$ROUX_ROOT"/}"
		if [ "$STYLE" = libretro ]; then
			patch --binary -d "$SRC" -p1 --no-backup-if-mismatch <"$ROUX_PS_PATCH" || exit 1
		else
			patch -d "$SRC" -p1 --no-backup-if-mismatch <"$ROUX_PS_PATCH" || exit 1
		fi
	done
}

ROUX_FINISH_TARGET() {
	[ -d "$PKG" ] || return 0
	ROUX_FT_SYSTEMD=$(find "$PKG" \( -name 'libsystemd*' -o -name 'libelogind*' -o -name 'systemctl' -o -name 'systemd' -type f \) -print | head -n 1)
	[ -z "$ROUX_FT_SYSTEMD" ] || ROUX_DIE "$NAME installed systemd ($ROUX_FT_SYSTEMD), which is never part of MustardOS"
	rm -rf "$PKG/usr/lib/systemd" "$PKG/lib/systemd"
	find "$PKG" -name '*.la' -type f -delete
	if [ "${NO_SYSROOT:-0}" = 1 ]; then
		: >"$STAMP.files"
		return 0
	fi
	mkdir -p "$ROUX_SYSROOT"
	cp -a --remove-destination "$PKG/." "$ROUX_SYSROOT/"
	(cd "$PKG" && find . ! -type d | LC_ALL=C sort) >"$STAMP.files"
}

ROUX_PLATFORM_DEPS() (
	for ROUX_PSR_DEP in "$@"; do
		ROUX_IS_VARIANT "$ROUX_PSR_DEP" || continue
		ROUX_LOAD_RECIPE "$ROUX_PSR_DEP"
		ROUX_PLATFORM_DEPS $DEPENDS
		[ "${NO_SYSROOT:-0}" = 1 ] || printf '%s\n' "$ROUX_PSR_DEP"
	done
)

ROUX_PLATFORM_SYSROOT() {
	rm -rf "$ROUX_SYSROOT"
	mkdir -p "$ROUX_SYSROOT"
	cp -al "$ROUX_ARCH_SYSROOT/." "$ROUX_SYSROOT/"
	# Only declared dependencies have finished installing when builds run in parallel.
	ROUX_PSR_PACKAGES=$(ROUX_PLATFORM_DEPS $DEPENDS)
	for ROUX_PSR_NAME in $(printf '%s\n' "$ROUX_PSR_PACKAGES" | awk '!seen[$0]++'); do
		[ -s "$ROUX_PLATFORM_OUT/stamp/$ROUX_PSR_NAME.files" ] || continue
		cp -a --remove-destination "$ROUX_PLATFORM_OUT/pkg/$ROUX_PSR_NAME/." "$ROUX_SYSROOT/"
	done
}

ROUX_RUN_PHASES() {
	[ "$PLATFORM_VARIANT" -eq 0 ] || ROUX_PLATFORM_SYSROOT
	ROUX_PREPARE_SOURCE
	rm -rf "$PKG"

	case "$KIND" in
		target) ROUX_TARGET_ENV ;;
		*) ROUX_HOST_ENV ;;
	esac
	[ "$STYLE" != libretro ] || ROUX_LIBRETRO_ENV

	if command -v do_configure >/dev/null 2>&1; then do_configure; else default_configure; fi
	if command -v do_build >/dev/null 2>&1; then do_build; else default_build; fi
	if command -v do_install >/dev/null 2>&1; then do_install; else default_install; fi
	if command -v do_post_install >/dev/null 2>&1; then do_post_install; fi

	[ "$KIND" != target ] || ROUX_FINISH_TARGET
}

ROUX_BUILD() {
	[ ! -e "$ROUX_SESSION/$1" ] || return 0
	ROUX_LOAD_RECIPE "$1"

	case " ${ROUX_CHAIN:-} " in
		*" $NAME "*) ROUX_DIE "Dependency loop through $NAME: ${ROUX_CHAIN:-}" ;;
	esac

	for ROUX_B_DEP in $HOST_DEPENDS $DEPENDS; do
		(
			ROUX_CHAIN="${ROUX_CHAIN:-} $1"
			ROUX_BUILD "$ROUX_B_DEP"
		)
	done

	ROUX_LOAD_RECIPE "$1"
	if ROUX_STAMP_CURRENT; then
		: >"$ROUX_SESSION/$1"
		return 0
	fi
	if [ -z "$ROUX_PLATFORM" ] && grep -q '^per_platform *= *yes' "$RECIPE"; then
		ROUX_DIE "$NAME is built for each platform, so build it with -p PLATFORM, such as ./roux -p PLATFORM build $NAME (./roux devices lists the platforms)"
	fi

	mkdir -p "${STAMP%/*}"
	exec 7>"$STAMP.lock"
	if ! flock -n 7; then
		ROUX_LOG "Waiting for another Roux to finish building $NAME"
		flock 7
	fi
	if ROUX_STAMP_CURRENT; then
		exec 7>&-
		: >"$ROUX_SESSION/$1"
		return 0
	fi

	case "$KIND" in
		meta)
			ROUX_RECIPE_HASH >"$STAMP"
			exec 7>&-
			: >"$ROUX_SESSION/$1"
			return 0
			;;
		source)
			ROUX_FETCH
			ROUX_RECIPE_HASH >"$STAMP"
			exec 7>&-
			: >"$ROUX_SESSION/$1"
			return 0
			;;
	esac

	ROUX_FETCH
	ROUX_LOG "Building $NAME ${VERSION:-} ($([ "$KIND" = host ] && echo host || echo "$ROUX_ARCH")$([ "$PLATFORM_VARIANT" -eq 1 ] && echo ", $ROUX_PLATFORM"))"
	ROUX_LOG_FILE=$LOG
	ROUX_STARTED=$(date +%s)

	(exec 7>&-; set -e; ROUX_RUN_PHASES) >"$ROUX_LOG_FILE" 2>&1 &
	ROUX_RC=0
	wait "$!" || ROUX_RC=$?
	if [ "$ROUX_RC" -ne 0 ]; then
		ROUX_HISTORY failed "$(($(date +%s) - ROUX_STARTED))"
		tail -n 40 "$ROUX_LOG_FILE" >&2
		ROUX_DIE "$NAME failed, the full log is $ROUX_LOG_FILE"
	fi

	ROUX_RECIPE_HASH >"$STAMP"
	exec 7>&-
	: >"$ROUX_SESSION/$1"
	ROUX_HISTORY built "$(($(date +%s) - ROUX_STARTED))"
	ROUX_LOG "Built $NAME in $(($(date +%s) - ROUX_STARTED))s"
}

ROUX_HISTORY() {
	printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" "$NAME" "${VERSION:-}" "$KIND" \
		"$([ "$KIND" = host ] && echo host || echo "$ROUX_ARCH")" "$([ "$PLATFORM_VARIANT" -eq 1 ] && echo "$ROUX_PLATFORM")" "$2" \
		>>"$ROUX_OUT_ROOT/history.tsv"
}

ROUX_CLEAN() {
	ROUX_LOAD_RECIPE "$1"
	mkdir -p "${STAMP%/*}"
	exec 7>"$STAMP.lock"
	flock 7
	if [ "$KIND" = target ] && [ -r "$STAMP.files" ]; then
		while IFS= read -r ROUX_CL_FILE; do
			rm -f "$ROUX_SYSROOT/${ROUX_CL_FILE#./}"
		done <"$STAMP.files"
	fi
	[ ! -d "$BLD" ] || chmod -R u+w "$BLD"
	rm -rf "$BLD" "$PKG" "$STAMP" "$STAMP.files"
	exec 7>&-
}

ROUX_MARK_CURRENT() {
	[ ! -e "$ROUX_SESSION/$1" ] || return 0
	[ ! -e "$ROUX_SESSION/$1.stale" ] || return 1
	case " ${ROUX_CHAIN:-} " in
		*" $1 "*) return 1 ;;
	esac
	ROUX_LOAD_RECIPE "$1"
	ROUX_MC_FRESH=1
	for ROUX_MC_DEP in $HOST_DEPENDS $DEPENDS; do
		(
			ROUX_CHAIN="${ROUX_CHAIN:-} $1"
			ROUX_MARK_CURRENT "$ROUX_MC_DEP"
		) || ROUX_MC_FRESH=0
	done
	ROUX_LOAD_RECIPE "$1"
	if [ "$ROUX_MC_FRESH" -eq 1 ] && ROUX_STAMP_CURRENT; then
		: >"$ROUX_SESSION/$1"
		return 0
	fi
	: >"$ROUX_SESSION/$1.stale"
	return 1
}

ROUX_BUILD_MANY() {
	(
		for ROUX_BM in "$@"; do ROUX_MARK_CURRENT "$ROUX_BM" || :; done
	)
	find "$ROUX_SESSION" -name '*.stale' -delete
	if [ "${ROUX_PARALLEL:-1}" -le 1 ]; then
		for ROUX_BM in "$@"; do ROUX_BUILD "$ROUX_BM"; done
		return
	fi
	set -- -- "$@"
	python3 "$ROUX_ROOT/lib/schedule.py" "$ROUX_RECIPE_CACHE" "$ROUX_PARALLEL" \
		"$ROUX_ROOT/roux" -a "$ROUX_ARCH" build-one "$@" || ROUX_DIE "The build stopped"
}
