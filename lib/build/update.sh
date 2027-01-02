#!/bin/sh

ROUX_UPDATE_DIR() {
	printf '%s' "$ROUX_WORKSPACE/update"
}

ROUX_UPDATE_TARGET() {
	printf '%s' "${ROUX_PLATFORM:-$ROUX_ARCH}"
}

ROUX_UPDATE_LAST() {
	ROUX_UL_FILE=$(ROUX_UPDATE_DIR)/.last-$(ROUX_UPDATE_TARGET)
	[ ! -r "$ROUX_UL_FILE" ] || cat "$ROUX_UL_FILE"
}

ROUX_UPDATE_SINCE() {
	awk -F '\t' -v since="$1" -v arch="$ROUX_ARCH" -v platform="${ROUX_PLATFORM:-}" '
		$1 >= since && $2 == "built" && $5 == "target" && $6 == arch && ($7 == "" || $7 == platform) && !seen[$3]++ { print $3 }
	' "$ROUX_OUT_ROOT/history.tsv" 2>/dev/null
}

ROUX_UPDATE_KEEP() {
	(
		ROUX_LOAD_RECIPE "$1"
		[ "$KIND" = target ] && [ "${BUILD_ONLY:-0}" = 0 ]
	)
}

ROUX_UPDATE_MATCH() {
	while IFS= read -r ROUX_UT_PATTERN; do
		# shellcheck disable=SC2254
		case "$1" in $ROUX_UT_PATTERN) return 0 ;; esac
	done <"$2"
	return 1
}

ROUX_UPDATE_ONLY() {
	find "$1" -type f -o -type l | while IFS= read -r ROUX_UO_FILE; do
		ROUX_UPDATE_MATCH "${ROUX_UO_FILE#"$1/"}" "$2" || rm -f "$ROUX_UO_FILE"
	done
}

ROUX_UPDATE_NEW() {
	(cd "$1" && find . -type f) | sed 's|^\./||' | while IFS= read -r ROUX_UN_FILE; do
		! ROUX_UPDATE_MATCH "$ROUX_UN_FILE" "$2" || printf '%s\n' "$ROUX_UN_FILE"
	done
}

ROUX_UPDATE_LINKS() {
	(cd "$1" && find . -type l) | sed 's|^\./||' | while IFS= read -r ROUX_UK_LINK; do
		printf '%s\t%s\n' "$(readlink "$1/$ROUX_UK_LINK")" "$ROUX_UK_LINK"
		rm -f "$1/$ROUX_UK_LINK"
	done
}

ROUX_UPDATE_PACK() {
	tar --sort=name --owner=0 --group=0 --numeric-owner -C "$1" -cf - . | xz -T0 >"$2" || ROUX_DIE "Could not write $2"
	find "$1" -type f ! -path "$1/opt/muos/config/system/build" -delete
	find "$1" -depth -type d -empty -delete
}

ROUX_UPDATE_ADD() {
	for ROUX_UA_PART in $(unzip -Z1 "$1" 'opt/muos/update/hold/*' | cut -d / -f 5 | sort -u); do
		[ ! -d "$2/opt/muos/update/hold/$ROUX_UA_PART" ] ||
			ROUX_DIE "$1 already has files for $ROUX_UA_PART, so put everything for it in one update"
	done
	unzip -q -o "$1" 'opt/muos/update/hold/*' -d "$2" || ROUX_DIE "$1 is not an update made by this version of Roux"
	for ROUX_UA_BUILD in "$2"/opt/muos/update/hold/*/root/opt/muos/config/system/build; do
		[ "$(cat "$ROUX_UA_BUILD")" = "$3" ] || ROUX_DIE "$1 has build $(cat "$ROUX_UA_BUILD") and this update has $3, so make both again"
	done
}

ROUX_UPDATE() {
	ROUX_UP_SINCE=
	ROUX_UP_NAME=
	ROUX_UP_SCRIPT=
	ROUX_UP_ADD=
	ROUX_UP_ALL=0
	ROUX_UP_ONLY=
	ROUX_UP_NEW=
	ROUX_UP_LIB32=0
	ROUX_UP_ON=
	set -- "$@" --end
	while [ "$1" != --end ]; do
		case "$1" in
			--since) ROUX_UP_SINCE=$2; shift 2 ;;
			--name) ROUX_UP_NAME=$2; shift 2 ;;
			--script) ROUX_UP_SCRIPT=$2; shift 2 ;;
			--add) ROUX_UP_ADD=$2; shift 2 ;;
			--all) ROUX_UP_ALL=1; shift ;;
			--only) ROUX_UP_ONLY="$ROUX_UP_ONLY$2
"; shift 2 ;;
			--new) ROUX_UP_NEW="$ROUX_UP_NEW$2
"; shift 2 ;;
			--lib32) ROUX_UP_LIB32=1; shift ;;
			--on) ROUX_UP_ON=$2; shift 2 ;;
			-*) ROUX_DIE "Unknown update option $1" ;;
			*) set -- "$@" "$1"; shift ;;
		esac
	done
	shift

	if [ "$ROUX_UP_SINCE" = last ]; then
		ROUX_UP_SINCE=$(ROUX_UPDATE_LAST)
		[ -n "$ROUX_UP_SINCE" ] || ROUX_DIE "No update has been made for $(ROUX_UPDATE_TARGET) yet, so give --since a date"
	fi
	[ -z "$ROUX_UP_SINCE" ] || set -- "$@" $(ROUX_UPDATE_SINCE "$ROUX_UP_SINCE")
	[ "$#" -gt 0 ] || [ "$ROUX_UP_LIB32" = 1 ] || ROUX_DIE "Nothing to put in the update: name packages, or use --since DATE (or --since last)"
	[ "$ROUX_UP_LIB32" = 0 ] || ROUX_LIB32_OPTIONS "$ROUX_PLATFORM" >/dev/null || ROUX_DIE "--lib32 needs -p with a platform that has the 32-bit pack"
	[ -z "$ROUX_UP_SCRIPT" ] || [ -r "$ROUX_UP_SCRIPT" ] || ROUX_DIE "No update script at $ROUX_UP_SCRIPT"
	case "$ROUX_UP_NAME" in *[!A-Za-z0-9.-]*) ROUX_DIE "--name takes letters, numbers, dots and hyphens, such as Box-Art-Crash-Fix" ;; esac
	case "$ROUX_UP_ON" in *[!0-9a-f]*) ROUX_DIE "--on takes one build ID, such as 979c89724" ;; esac
	[ -z "$ROUX_UP_ADD" ] || [ -r "$ROUX_UP_ADD" ] || ROUX_DIE "No update at $ROUX_UP_ADD"

	ROUX_UP_BUILD=$(git -c safe.directory="$ROUX_REPO_ROOT/internal" -C "$ROUX_REPO_ROOT/internal" rev-parse --short HEAD) ||
		ROUX_DIE "Could not read the build ID from $ROUX_REPO_ROOT/internal"

	ROUX_UP_PACKAGES=
	for ROUX_UP_P in "$@"; do
		case " $ROUX_UP_PACKAGES " in *" $ROUX_UP_P "*) continue ;; esac
		ROUX_LOAD_RECIPE "$ROUX_UP_P"
		if ROUX_UPDATE_KEEP "$ROUX_UP_P"; then
			ROUX_UP_PACKAGES="$ROUX_UP_PACKAGES $ROUX_UP_P"
		else
			ROUX_LOG "Leaving out $ROUX_UP_P, which installs nothing on the device"
		fi
	done
	[ -n "$ROUX_UP_PACKAGES" ] || [ "$ROUX_UP_LIB32" = 1 ] || ROUX_DIE "None of those packages install anything on the device"
	ROUX_LOG "Update for $(ROUX_UPDATE_TARGET):$ROUX_UP_PACKAGES$([ "$ROUX_UP_LIB32" = 0 ] || printf ' 32-bit pack')"

	[ -z "$ROUX_UP_PACKAGES" ] || ROUX_BUILD_MANY $ROUX_UP_PACKAGES
	[ "$ROUX_UP_LIB32" = 0 ] || "$ROUX_ROOT/roux" -a armhf -p "$ROUX_PLATFORM" lib32 || ROUX_DIE "The 32-bit pack for $ROUX_PLATFORM did not build"

	ROUX_UP_DIR=$(ROUX_UPDATE_DIR)
	ROUX_UP_STAGE=$ROUX_UP_DIR/.stage-$(ROUX_UPDATE_TARGET)
	ROUX_UP_PART=$ROUX_UP_STAGE/opt/muos/update/hold/$ROUX_MESON_CPU_FAMILY
	[ -z "$ROUX_PLATFORM" ] || [ "$ROUX_UP_ALL" = 1 ] || ROUX_UP_PART=$ROUX_UP_PART-$ROUX_PLATFORM
	ROUX_UP_ROOT=$ROUX_UP_PART/root
	rm -rf "$ROUX_UP_STAGE"
	mkdir -p "$ROUX_UP_ROOT"
	[ -z "$ROUX_UP_PACKAGES" ] || ROUX_COPY_PACKAGES "$ROUX_UP_ROOT" $ROUX_UP_PACKAGES
	[ "$ROUX_UP_LIB32" = 0 ] || install -D -m 0644 "$ROUX_OUT_ROOT/armhf/platform/$ROUX_PLATFORM/lib32.sqfs" "$ROUX_UP_ROOT/opt/muos/share/lib32.sqfs"

	case "$ROUX_UP_PACKAGES " in
		*" libretro-"*)
			[ -n "$ROUX_PLATFORM" ] || ROUX_DIE "Updates with libretro cores carry the core catalogue, which needs -p PLATFORM"
			ROUX_LOG "Assembling the $ROUX_PLATFORM rootfs for its complete core catalogue"
			ROUX_ROOTFS mustardos
			ROUX_UP_CATALOGUE=$(ROUX_ROOTFS_DIR mustardos)/opt/muos/share/info/manifest/core
			[ -d "$ROUX_UP_CATALOGUE" ] || ROUX_DIE "The assembled rootfs has no core catalogue"
			mkdir -p "$ROUX_UP_ROOT/opt/muos/share/info/manifest"
			cp -a "$ROUX_UP_CATALOGUE" "$ROUX_UP_ROOT/opt/muos/share/info/manifest/"
			;;
	esac

	if [ -n "$ROUX_UP_ONLY$ROUX_UP_NEW" ]; then
		printf '%s' "$ROUX_UP_ONLY$ROUX_UP_NEW" >"$ROUX_UP_PART/partial"
		ROUX_UPDATE_ONLY "$ROUX_UP_ROOT" "$ROUX_UP_PART/partial"
	fi
	if [ -n "$ROUX_UP_NEW" ]; then
		printf '%s' "$ROUX_UP_NEW" >"$ROUX_UP_STAGE/new"
		ROUX_UPDATE_NEW "$ROUX_UP_ROOT" "$ROUX_UP_STAGE/new" >"$ROUX_UP_PART/new"
		rm -f "$ROUX_UP_STAGE/new"
	fi
	ROUX_UPDATE_LINKS "$ROUX_UP_ROOT" >"$ROUX_UP_PART/links"
	[ -s "$ROUX_UP_PART/links" ] || rm -f "$ROUX_UP_PART/links"
	find "$ROUX_UP_ROOT" -depth -type d -empty -delete
	[ -d "$ROUX_UP_ROOT" ] || [ -f "$ROUX_UP_PART/links" ] || ROUX_DIE "The packages left nothing to install"
	mkdir -p "$ROUX_UP_ROOT/opt/muos/config/system"
	printf '%s' "$ROUX_UP_BUILD" >"$ROUX_UP_ROOT/opt/muos/config/system/build"
	printf '%s_%s\n' "$ROUX_RELEASE_VERSION" "$ROUX_RELEASE_CODENAME" >"$ROUX_UP_ROOT/opt/muos/config/system/version"
	if [ -n "$ROUX_PLATFORM" ] && [ "$ROUX_UP_ALL" = 0 ]; then
		(cd "$ROUX_ROOT/device" && grep -lix "DEVICE_PLATFORM=$ROUX_PLATFORM" ./*/device.conf | cut -d / -f 2) >"$ROUX_UP_PART/devices"
		ROUX_UPDATE_PACK "$ROUX_UP_ROOT" "$ROUX_UP_PART/files.tar.xz"
	fi
	[ -z "$ROUX_UP_SCRIPT" ] || install -m 0755 "$ROUX_UP_SCRIPT" "$ROUX_UP_PART/script.sh"
	[ -z "$ROUX_UP_ADD" ] || ROUX_UPDATE_ADD "$ROUX_UP_ADD" "$ROUX_UP_STAGE" "$ROUX_UP_BUILD"
	sed -e "s/@VERSION@/${ROUX_RELEASE_VERSION}_$ROUX_RELEASE_CODENAME/" -e "s/@BUILDS@/${ROUX_UP_ON:+$ROUX_UP_ON $ROUX_UP_BUILD}/" \
		"$ROUX_ROOT/packages/files/update/install.sh" >"$ROUX_UP_STAGE/opt/update.sh"
	chmod 0755 "$ROUX_UP_STAGE/opt/update.sh"

	(cd "$ROUX_UP_STAGE" && find . -type f | sed 's|^\./||' | LC_ALL=C sort | while IFS= read -r ROUX_UP_FILE; do
		printf '%s  %s\n' "$(sha256sum <"$ROUX_UP_FILE" | cut -d ' ' -f 1)" "$ROUX_UP_FILE"
	done) >"$ROUX_UP_DIR/manifest.sha256.new"
	mv -f "$ROUX_UP_DIR/manifest.sha256.new" "$ROUX_UP_STAGE/manifest.sha256"

	ROUX_UP_STAMP=$(date '+%Y-%m-%d %H:%M:%S')
	ROUX_UP_FOR=_$(ROUX_UPDATE_TARGET)
	[ "$ROUX_UP_ALL" = 0 ] || ROUX_UP_FOR=_$ROUX_ARCH
	[ -z "$ROUX_UP_ADD" ] || ROUX_UP_FOR=
	ROUX_UP_FILE=$ROUX_UP_DIR/MustardOS_Patch${ROUX_UP_FOR}_$ROUX_RELEASE_VERSION${ROUX_UP_NAME:+_$ROUX_UP_NAME}_$ROUX_UP_BUILD.muxupd
	rm -f "$ROUX_UP_FILE"
	(cd "$ROUX_UP_STAGE" && find . -type f | sed 's|^\./||' | LC_ALL=C sort | zip -q -X -9 "$ROUX_UP_FILE" -@) ||
		ROUX_DIE "Could not write $ROUX_UP_FILE"
	printf '%s\n' "$ROUX_UP_STAMP" >"$ROUX_UP_DIR/.last-$(ROUX_UPDATE_TARGET)"
	ROUX_UP_COUNT=$(($(wc -l <"$ROUX_UP_STAGE/manifest.sha256")))
	rm -rf "$ROUX_UP_STAGE"
	ROUX_LOG "Wrote $ROUX_UP_FILE ($ROUX_UP_COUNT files, $(du -h "$ROUX_UP_FILE" | cut -f 1))"
	ROUX_LOG "It installs on $ROUX_RELEASE_VERSION $ROUX_RELEASE_CODENAME${ROUX_UP_ON:+ build $ROUX_UP_ON} only and changes the build ID to $ROUX_UP_BUILD"
	ROUX_LOG "Users copy it to the ARCHIVE folder on a storage card and install it from Applications > Archive Manager"
}
