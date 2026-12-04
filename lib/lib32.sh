#!/bin/sh

# Prints a platform's words from config/release/lib32.list, failing when it is not listed.
ROUX_LIB32_OPTIONS() {
	sed -e 's/#.*//' "$ROUX_ROOT/config/release/lib32.list" | awk -v p="$1" '$1 == p { $1 = ""; print; found = 1 } END { exit !found }'
}

# Builds sets/lib32.list for armhf and packs its libraries, with the platform's own 32-bit SDL2 video
# driver and vendor GPU libraries, into a squashfs that the device mounts at /usr/lib32.
ROUX_LIB32() {
	[ -n "$ROUX_PLATFORM" ] || ROUX_DIE "The 32-bit pack is per platform: ./roux -a armhf -p PLATFORM lib32"
	[ "$ROUX_LIBDIR" = /usr/lib32 ] || ROUX_DIE "Build the 32-bit pack with -a armhf, such as ./roux -a armhf -p $ROUX_PLATFORM lib32"

	set -- $(ROUX_SET_PACKAGES lib32)
	[ -z "${ROUX_SDL2_VIDEO:-}" ] || set -- "$@" sdl2-video
	ROUX_BUILD_MANY "$@"

	ROUX_L32_HOST=$(cat "$ROUX_ROOT/config/arch/$ROUX_ARCH.compat")
	"$ROUX_ROOT/roux" -a "$ROUX_L32_HOST" -p "$ROUX_PLATFORM" build vendor || ROUX_DIE "The $ROUX_PLATFORM vendor files did not build"
	ROUX_L32_VENDOR=$ROUX_OUT_ROOT/$ROUX_L32_HOST/platform/$ROUX_PLATFORM/pkg/vendor/usr/lib32

	ROUX_L32_STAGE=$(mktemp -d "$ROUX_PLATFORM_OUT/.lib32.XXXXXX")
	mkdir -p "$ROUX_L32_STAGE/root" "$ROUX_L32_STAGE/pack"
	ROUX_FRESH runtime "$@" >"$ROUX_L32_STAGE/members" || ROUX_DIE "Could not list what the 32-bit set needs"
	while IFS= read -r ROUX_L32_PKG; do
		ROUX_LOAD_RECIPE "$ROUX_L32_PKG"
		[ -d "$PKG" ] || continue
		ROUX_COPY_RUNTIME "$ROUX_L32_STAGE/root" "$ROUX_L32_STAGE"
	done <"$ROUX_L32_STAGE/members"

	# glibc, the GCC runtime and a few others install into /lib and /usr/lib; everything lands in one folder.
	for ROUX_L32_DIR in lib usr/lib usr/lib32; do
		[ ! -d "$ROUX_L32_STAGE/root/$ROUX_L32_DIR" ] || cp -a --remove-destination "$ROUX_L32_STAGE/root/$ROUX_L32_DIR/." "$ROUX_L32_STAGE/pack/"
	done
	[ ! -d "$ROUX_L32_VENDOR" ] || cp -a --remove-destination "$ROUX_L32_VENDOR/." "$ROUX_L32_STAGE/pack/"
	case " $(ROUX_LIB32_OPTIONS "$ROUX_PLATFORM") " in
		*" mugl "*)
			"$ROUX_ROOT/roux" -a "$ROUX_L32_HOST" -p "$ROUX_PLATFORM" frontend || ROUX_DIE "The frontend, which carries mugl, did not build"
			ROUX_L32_MUGL=$ROUX_OUT_ROOT/$ROUX_L32_HOST/pkg/frontend/opt/muos/frontend/lib32
			[ -f "$ROUX_L32_MUGL/libGLESv2.so.2" ] || ROUX_DIE "The frontend built no 32-bit mugl client in $ROUX_L32_MUGL"
			cp -a --remove-destination "$ROUX_L32_MUGL/." "$ROUX_L32_STAGE/pack/"
			;;
	esac
	# SDL reads the controller map beside its library; the 64-bit copy is the one sdl_map.sh keeps current.
	ln -sfn /usr/lib/gamecontrollerdb.txt "$ROUX_L32_STAGE/pack/gamecontrollerdb.txt"
	rm -rf "$ROUX_L32_STAGE/pack/pkgconfig" "$ROUX_L32_STAGE/pack/cmake" "$ROUX_L32_STAGE/pack/systemd" "$ROUX_L32_STAGE/pack/udev"
	[ -e "$ROUX_L32_STAGE/pack/ld-linux-armhf.so.3" ] || ROUX_DIE "The 32-bit pack has no ld-linux-armhf.so.3"

	ROUX_L32_FILE=$ROUX_PLATFORM_OUT/lib32.sqfs
	rm -f "$ROUX_L32_FILE.new"
	mksquashfs "$ROUX_L32_STAGE/pack" "$ROUX_L32_FILE.new" -comp lz4 -Xhc -b 131072 -noappend -no-xattrs -all-root \
		-all-time 0 -mkfs-time 0 -reproducible -quiet -no-progress || ROUX_DIE "mksquashfs could not pack the 32-bit libraries"
	mv -f "$ROUX_L32_FILE.new" "$ROUX_L32_FILE"
	rm -rf "$ROUX_L32_STAGE"
	ROUX_LOG "Packed $ROUX_L32_FILE ($(du -h "$ROUX_L32_FILE" | cut -f 1))"
}
