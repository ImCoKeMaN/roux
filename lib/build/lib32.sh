#!/bin/sh

# Prints a platform's PLATFORM_LIB32, failing when it has none.
ROUX_LIB32_OPTIONS() {
	PLATFORM_VALUE "$ROUX_ROOT" "$1" PLATFORM_LIB32 | grep .
}

# Builds packages/sets/lib32.list for armhf and packs its libraries, with the platform's own 32-bit SDL2 video
# driver and vendor GPU libraries, into a squashfs that the device mounts at /usr/lib32.
ROUX_LIB32() {
	[ -n "$ROUX_PLATFORM" ] || ROUX_DIE "The 32-bit pack is per platform: ./roux -a armhf -p PLATFORM lib32"
	[ "$ROUX_LIBDIR" = /usr/lib32 ] || ROUX_DIE "Build the 32-bit pack with -a armhf, such as ./roux -a armhf -p $ROUX_PLATFORM lib32"

	set -- $(ROUX_SET_PACKAGES lib32)
	[ -z "${ROUX_SDL_VIDEO:-}" ] || set -- "$@" sdl2-video
	ROUX_BUILD_MANY "$@"

	ROUX_L32_HOST=$(ARCH_VALUE "$ROUX_ROOT" "$ROUX_ARCH" ARCH_BESIDE)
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
			"$ROUX_ROOT/roux" -a "$ROUX_L32_HOST" -p "$ROUX_PLATFORM" build frontend || ROUX_DIE "The frontend, which carries mugl, did not build"
			ROUX_L32_MUGL=$ROUX_OUT_ROOT/$ROUX_L32_HOST/platform/$ROUX_PLATFORM/pkg/frontend/opt/muos/frontend/lib32
			[ -f "$ROUX_L32_MUGL/libGLESv2.so.2" ] && [ -f "$ROUX_L32_MUGL/libEGL.so.1" ] ||
				"$ROUX_ROOT/roux" -a "$ROUX_L32_HOST" -p "$ROUX_PLATFORM" frontend || ROUX_DIE "The frontend, which carries mugl, did not build"
			for ROUX_L32_NEED in libGLESv2.so.2 libEGL.so.1; do
				[ -f "$ROUX_L32_MUGL/$ROUX_L32_NEED" ] ||
					ROUX_DIE "The frontend built no 32-bit $ROUX_L32_NEED for the $ROUX_PLATFORM. Update $ROUX_REPO_ROOT/frontend with ./roux repos, then try again. Its log is $ROUX_OUT_ROOT/$ROUX_L32_HOST/platform/$ROUX_PLATFORM/log/frontend.log"
			done
			cp -a --remove-destination "$ROUX_L32_MUGL/." "$ROUX_L32_STAGE/pack/"
			ln -sfn libEGL.so.1 "$ROUX_L32_STAGE/pack/libEGL.so"
			ln -sfn libGLESv2.so.2 "$ROUX_L32_STAGE/pack/libGLESv2.so"
			;;
	esac
	# SDL reads the controller map beside its library; the 64-bit copy is the one sdl_map.sh keeps current.
	ln -sfn /usr/lib/gamecontrollerdb.txt "$ROUX_L32_STAGE/pack/gamecontrollerdb.txt"
	rm -rf "$ROUX_L32_STAGE/pack/pkgconfig" "$ROUX_L32_STAGE/pack/cmake" "$ROUX_L32_STAGE/pack/systemd" "$ROUX_L32_STAGE/pack/udev"
	for ROUX_L32_NEED in ld-linux-armhf.so.3 libEGL.so libGLESv2.so; do
		[ -e "$ROUX_L32_STAGE/pack/$ROUX_L32_NEED" ] || ROUX_DIE "The 32-bit pack has no $ROUX_L32_NEED"
	done

	ROUX_L32_FILE=$ROUX_PLATFORM_OUT/lib32.sqfs
	ROUX_L32_KEY=$(python3 -I "$ROUX_ROOT/lib/image/layer.py" result "$ROUX_L32_STAGE/pack" "$(PLATFORM_PACK_OPTIONS "$ROUX_ROOT" "$ROUX_PLATFORM")") ||
		ROUX_DIE "Could not list the 32-bit libraries"
	if [ -f "$ROUX_L32_FILE" ] && [ "$(cat "$ROUX_L32_FILE.key" 2>/dev/null)" = "$ROUX_L32_KEY $(stat -c '%s %Y' "$ROUX_L32_FILE")" ]; then
		rm -rf "$ROUX_L32_STAGE"
		ROUX_OK "The 32-bit libraries have not changed"
		return 0
	fi
	rm -f "$ROUX_L32_FILE.new"
	mksquashfs "$ROUX_L32_STAGE/pack" "$ROUX_L32_FILE.new" $(PLATFORM_PACK_OPTIONS "$ROUX_ROOT" "$ROUX_PLATFORM") -b 131072 -noappend -no-xattrs -all-root \
		-all-time 0 -mkfs-time 0 -reproducible -quiet -no-progress || ROUX_DIE "mksquashfs could not pack the 32-bit libraries"
	if cmp -s "$ROUX_L32_FILE.new" "$ROUX_L32_FILE"; then
		rm -f "$ROUX_L32_FILE.new"
	else
		mv -f "$ROUX_L32_FILE.new" "$ROUX_L32_FILE"
	fi
	printf '%s %s\n' "$ROUX_L32_KEY" "$(stat -c '%s %Y' "$ROUX_L32_FILE")" >"$ROUX_L32_FILE.key"
	rm -rf "$ROUX_L32_STAGE"
	ROUX_OK "Packed $ROUX_L32_FILE ($(du -h "$ROUX_L32_FILE" | cut -f 1))"
}
