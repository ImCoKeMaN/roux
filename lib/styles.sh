#!/bin/sh

ROUX_PREFIX() {
	case "$KIND" in
		host) printf '%s' "$ROUX_HOST" ;;
		toolchain) printf '%s' "$ROUX_TOOLCHAIN" ;;
		*) printf '/usr' ;;
	esac
}

ROUX_DESTDIR() {
	case "$KIND" in
		target) printf '%s' "$PKG" ;;
		*) printf '' ;;
	esac
}

default_configure() {
	eval "set -- $OPTS"
	mkdir -p "$OBJ"
	case "$STYLE" in
		autotools)
			if [ "$KIND" = target ]; then
				(cd "$OBJ" && "$SRC/configure" \
					--build="$ROUX_BUILD_TRIPLET" \
					--host="$ROUX_TARGET" \
					--prefix=/usr \
					--sysconfdir=/etc \
					--localstatedir=/var \
					--libdir=/usr/lib \
					--disable-static \
					--enable-shared \
					--disable-nls \
					--disable-doc \
					"$@")
			else
				(cd "$OBJ" && "$SRC/configure" --prefix="$(ROUX_PREFIX)" "$@")
			fi
			;;
		meson)
			if [ "$KIND" = target ]; then
				meson setup "$OBJ" "$SRC" \
					--cross-file "$ROUX_MESON_CROSS" \
					--prefix=/usr \
					--sysconfdir=/etc \
					--localstatedir=/var \
					--libdir=lib \
					--buildtype=release \
					--wrap-mode=nodownload \
					-Ddefault_library=shared \
					"$@"
			else
				meson setup "$OBJ" "$SRC" --prefix="$(ROUX_PREFIX)" --buildtype=release --wrap-mode=nodownload "$@"
			fi
			;;
		cmake)
			if [ "$KIND" = target ]; then
				cmake -S "$SRC" -B "$OBJ" -G Ninja \
					-DCMAKE_TOOLCHAIN_FILE="$ROUX_CMAKE_CROSS" \
					-DCMAKE_INSTALL_PREFIX=/usr \
					-DCMAKE_INSTALL_LIBDIR=lib \
					-DCMAKE_BUILD_TYPE=Release \
					-DBUILD_SHARED_LIBS=ON \
					"$@"
			else
				cmake -S "$SRC" -B "$OBJ" -G Ninja -DCMAKE_INSTALL_PREFIX="$(ROUX_PREFIX)" -DCMAKE_BUILD_TYPE=Release "$@"
			fi
			;;
		libretro) cd "$SRC" || ROUX_DIE "$NAME has no source folder" ;;
		make | custom | none) ;;
		*) ROUX_DIE "$NAME has an unknown style $STYLE" ;;
	esac
}

default_build() {
	case "$STYLE" in
		autotools) make -C "$OBJ" -j"$ROUX_JOBS" ;;
		meson | cmake) ninja -C "$OBJ" -j "$ROUX_JOBS" ;;
		make) make -C "$SRC" -j"$ROUX_JOBS" ;;
		libretro) libretro_make ;;
		custom | none) ;;
	esac
}

default_install() {
	ROUX_DEST=$(ROUX_DESTDIR)
	case "$STYLE" in
		autotools) make -C "$OBJ" DESTDIR="$ROUX_DEST" install ;;
		meson | cmake) DESTDIR="$ROUX_DEST" ninja -C "$OBJ" install ;;
		make) make -C "$SRC" DESTDIR="$ROUX_DEST" PREFIX=/usr install ;;
		libretro) libretro_install ;;
		custom | none) ;;
	esac
}

ROUX_LIBRETRO_ENV() {
	unset CPP AS LD NM OBJDUMP READELF CFLAGS CXXFLAGS CPPFLAGS LDFLAGS
	TARGET_ARCH=$ROUX_ARCH
	MAKE_CORES=$ROUX_JOBS
	case "$ROUX_ARCH" in
		aarch64)
			LIBRETRO_ARCH_FLAGS='-march=armv8-a+crc+crypto -mtune=cortex-a53'
			LIBRETRO_MACHINE=AArch64
			LIBRETRO_DYNAREC=aarch64
			LIBRETRO_LCPU=arm64
			LIBRETRO_NEON=1
			;;
		*) ROUX_DIE "$NAME has no libretro settings for $ROUX_ARCH" ;;
	esac
	CC="${ROUX_CROSS}gcc --sysroot=$ROUX_SYSROOT -Wno-error=incompatible-pointer-types -Wno-error=implicit-function-declaration -Wno-error=int-conversion -Wno-error=implicit-int -Wno-error=return-mismatch"
	CXX="${ROUX_CROSS}g++ --sysroot=$ROUX_SYSROOT"
	AR=${ROUX_CROSS}ar
	RANLIB=${ROUX_CROSS}ranlib
	STRIP=${ROUX_CROSS}strip
	OBJCOPY=${ROUX_CROSS}objcopy
	LIBRETRO_BIN=$BLD/libretro-bin
	rm -rf "$LIBRETRO_BIN"
	mkdir -p "$LIBRETRO_BIN"
	for LIBRETRO_TOOL in "$ROUX_CROSS"*; do
		LIBRETRO_TOOL_NAME=${LIBRETRO_TOOL##*/"$ROUX_TARGET"-}
		for LIBRETRO_TOOL_PREFIX in "$ROUX_TARGET-" "$ROUX_ARCH-linux-" "$ROUX_ARCH-linux-gnu-" "$ROUX_ARCH-buildroot-linux-gnu-"; do
			ln -sf "$LIBRETRO_TOOL" "$LIBRETRO_BIN/$LIBRETRO_TOOL_PREFIX$LIBRETRO_TOOL_NAME"
		done
	done
	PATH=$LIBRETRO_BIN:$PATH
	H700_TOOLCHAIN_FILE=$ROUX_CMAKE_CROSS
	unset CMAKE_GENERATOR CMAKE_MAKE_PROGRAM
	export CC CXX AR RANLIB STRIP OBJCOPY PATH H700_TOOLCHAIN_FILE
}

libretro_phase() {
	LIBRETRO_PHASE=$BLD/libretro-phase.$$
	cat >"$LIBRETRO_PHASE"
	(
		set -e
		. "$LIBRETRO_PHASE"
	) || ROUX_DIE "$NAME failed in its build commands"
	while IFS= read -r LIBRETRO_LINE; do
		case "$LIBRETRO_LINE" in
			cd | "cd "*)
				set -- $LIBRETRO_LINE
				cd "${2:-$HOME}" || ROUX_DIE "$NAME could not follow $LIBRETRO_LINE"
				;;
		esac
	done <"$LIBRETRO_PHASE"
	rm -f "$LIBRETRO_PHASE"
}

libretro_arg() {
	case $1 in
		OVERRIDE_CC=*) printf '%s\n' "OVERRIDE_CC=$CC $LIBRETRO_ARCH_FLAGS" ;;
		OVERRIDE_CXX=*) printf '%s\n' "OVERRIDE_CXX=$CXX $LIBRETRO_ARCH_FLAGS" ;;
		OVERRIDE_LD=*) printf '%s\n' "OVERRIDE_LD=$CXX $LIBRETRO_ARCH_FLAGS" ;;
		CC=*) printf '%s\n' "CC=$CC $LIBRETRO_ARCH_FLAGS" ;;
		CXX=*) printf '%s\n' "CXX=$CXX $LIBRETRO_ARCH_FLAGS" ;;
		LD=*) printf '%s\n' "LD=$CXX $LIBRETRO_ARCH_FLAGS" ;;
		AR=*) printf '%s\n' "AR=$AR" ;;
		RANLIB=*) printf '%s\n' "RANLIB=$RANLIB" ;;
		STRIP=*) printf '%s\n' "STRIP=$STRIP" ;;
		WITH_DYNAREC=*) printf '%s\n' "WITH_DYNAREC=$LIBRETRO_DYNAREC" ;;
		LCPU=*) printf '%s\n' "LCPU=$LIBRETRO_LCPU" ;;
		HAVE_NEON=*) printf '%s\n' "HAVE_NEON=$LIBRETRO_NEON" ;;
		HAVE_LTCG=*) printf '%s\n' "HAVE_LTCG=$LIBRETRO_NEON" ;;
		*) printf '%s\n' "$1" ;;
	esac
}

libretro_make() {
	[ "$MAKEFILE" != none ] || return 0
	eval "set -- $OPTS"
	LIBRETRO_COUNT=$#
	while [ "$LIBRETRO_COUNT" -gt 0 ]; do
		set -- "$@" "$(libretro_arg "$1")"
		shift
		LIBRETRO_COUNT=$((LIBRETRO_COUNT - 1))
	done
	[ -z "$MAKE_TARGET" ] || set -- "$@" "$MAKE_TARGET"
	make -j"$ROUX_JOBS" -f "$MAKEFILE" "CC=$CC" "CXX=$CXX" "AR=$AR" "RANLIB=$RANLIB" "STRIP=$STRIP" "$@"
}

libretro_install() {
	LIBRETRO_DEST=$PKG/opt/muos/share/core
	mkdir -p "$LIBRETRO_DEST"
	for LIBRETRO_OUT in $OUTPUTS; do
		[ -f "$LIBRETRO_OUT" ] || ROUX_DIE "$NAME did not produce $LIBRETRO_OUT"
		case "$LIBRETRO_OUT" in
			*.so)
				LIBRETRO_GOT=$("$ROUX_CROSS"readelf -h "$LIBRETRO_OUT" | sed -n 's/^[[:space:]]*Machine:[[:space:]]*//p')
				[ "$LIBRETRO_GOT" = "$LIBRETRO_MACHINE" ] || ROUX_DIE "$NAME built $LIBRETRO_OUT for ${LIBRETRO_GOT:-no machine}, not $LIBRETRO_MACHINE"
				;;
		esac
		install -m 755 "$LIBRETRO_OUT" "$LIBRETRO_DEST/${LIBRETRO_OUT##*/}"
	done
	if [ -f "$FILES/manifest.json" ]; then
		install -Dm 644 "$FILES/manifest.json" "$PKG/opt/muos/share/info/manifest/libretro/$NAME.json"
	fi
}
