#!/bin/sh

ROUX_XTOOL_MAP() {
	sed -e 's/#.*//' "$ROUX_ROOT/config/release/platforms.conf" | awk -F '|' '$4 != "" { printf "%s:%s:%s\n", $4, $1, $5 }'
}

ROUX_XTOOL_ALL() {
	ROUX_XA_DIR=${1:-$ROUX_OUT/xtool}
	mkdir -p "$ROUX_XA_DIR"
	ROUX_XA_DIR=$(CDPATH='' cd -- "$ROUX_XA_DIR" && pwd)
	for ROUX_XA_ITEM in $(ROUX_XTOOL_MAP); do
		ROUX_XA_SOC=${ROUX_XA_ITEM%%:*}
		ROUX_XA_REST=${ROUX_XA_ITEM#*:}
		"$ROUX_ROOT/roux" -a "$ROUX_ARCH" -p "${ROUX_XA_REST%%:*}" xtool-one "$ROUX_XA_DIR" "$ROUX_XA_SOC" "${ROUX_XA_REST#*:}" ||
			ROUX_DIE "Could not prepare the $ROUX_XA_SOC toolchain environment"
	done
	ROUX_LOG "Emulator toolchain environments are in $ROUX_XA_DIR, so build with XTOOL=$ROUX_XA_DIR"
}

ROUX_XTOOL_ONE() {
	ROUX_XO_DIR=$1
	ROUX_XO_SOC=$2
	ROUX_XO_TUNE=$3
	ROUX_XO_DEVICE=$(printf '%s' "$ROUX_XO_SOC" | tr '[:lower:]' '[:upper:]')
	[ -n "$ROUX_PLATFORM" ] || ROUX_DIE "xtool-one needs a platform"

	# shellcheck disable=SC2046
	ROUX_BUILD_MANY $(ROUX_SET_PACKAGES base)

	ROUX_XO_ROOT=$ROUX_XO_DIR/$ROUX_XO_SOC
	ROUX_XO_SYSROOT=$ROUX_XO_ROOT/sysroot
	ROUX_XO_BIN=$ROUX_XO_ROOT/bin
	ROUX_LOG "Preparing $ROUX_XO_SOC from $ROUX_PLATFORM"
	rm -rf "$ROUX_XO_ROOT"
	mkdir -p "$ROUX_XO_SYSROOT" "$ROUX_XO_BIN"
	cp -al "$ROUX_ARCH_SYSROOT/." "$ROUX_XO_SYSROOT/"
	for ROUX_XO_FILES in "$ROUX_PLATFORM_OUT"/stamp/*.files; do
		[ -s "$ROUX_XO_FILES" ] || continue
		ROUX_XO_PKG=$ROUX_PLATFORM_OUT/pkg/$(basename "$ROUX_XO_FILES" .files)
		[ -d "$ROUX_XO_PKG" ] || continue
		cp -a --remove-destination "$ROUX_XO_PKG/." "$ROUX_XO_SYSROOT/"
	done
	[ ! -d "$ROUX_OUT/pkg/libglvnd/usr/lib" ] || cp -a --remove-destination "$ROUX_OUT/pkg/libglvnd/usr/lib/." "$ROUX_XO_SYSROOT/usr/lib/"
	if [ -e "$ROUX_XO_SYSROOT/usr/lib/libgbm.so.1" ]; then
		grep -v '^#' "$ROUX_XO_SYSROOT/usr/include/gbm.h" | grep -oE '\bgbm_[a-z0-9_]+\(' | tr -d '(' | sort -u |
			sed 's/.*/void &(void) {}/' >"$ROUX_XO_ROOT/gbm-stub.c"
		"$ROUX_TOOLCHAIN/bin/$ROUX_TARGET-gcc" -shared -fPIC -Wl,-soname,libgbm.so.1 -o "$ROUX_XO_ROOT/libgbm-stub.so" "$ROUX_XO_ROOT/gbm-stub.c" ||
			ROUX_DIE "Could not build the libgbm link stub"
		rm -f "$ROUX_XO_SYSROOT/usr/lib/libgbm.so"
		cp "$ROUX_XO_ROOT/libgbm-stub.so" "$ROUX_XO_SYSROOT/usr/lib/libgbm.so"
	else
		rm -f "$ROUX_XO_SYSROOT/usr/lib/pkgconfig/gbm.pc" "$ROUX_XO_SYSROOT/usr/include/gbm.h"
	fi

	for ROUX_XO_TOOL in "$ROUX_TOOLCHAIN/bin/$ROUX_TARGET"-*; do
		ROUX_XO_NAME=${ROUX_XO_TOOL##*/}
		case "${ROUX_XO_NAME#"$ROUX_TARGET"-}" in
			gcc | g++ | cc | c++ | cpp)
				printf '#!/bin/sh\nexec "%s" --sysroot="%s" "$@"\n' "$ROUX_XO_TOOL" "$ROUX_XO_SYSROOT" >"$ROUX_XO_BIN/$ROUX_XO_NAME"
				chmod 0755 "$ROUX_XO_BIN/$ROUX_XO_NAME"
				;;
			*) ln -sf "$ROUX_XO_TOOL" "$ROUX_XO_BIN/$ROUX_XO_NAME" ;;
		esac
	done
	ln -sf "$(command -v pkg-config || command -v pkgconf)" "$ROUX_XO_BIN/$ROUX_TARGET-pkg-config"

	cat >"$ROUX_XO_DIR/$ROUX_XO_SOC-muos-cc.sh" <<ROUX_XO_ENV
#!/bin/sh

XHOSTP=$ROUX_TARGET
XHOST=\$XHOSTP
XBIN=$ROUX_XO_BIN
SYSROOT=$ROUX_XO_SYSROOT
CPU_TUNE=\${CPU_TUNE:-$ROUX_XO_TUNE}
PATH=\$XBIN:\$PATH
CROSS_COMPILE=\$XHOSTP-
CC=\$XHOSTP-gcc
CXX=\$XHOSTP-g++
CPP="\$XHOSTP-gcc -E"
AR=\$XHOSTP-gcc-ar
NM=\$XHOSTP-gcc-nm
RANLIB=\$XHOSTP-gcc-ranlib
LD=\$XHOSTP-ld
STRIP=\$XHOSTP-strip
OBJCOPY=\$XHOSTP-objcopy
PKG_CONFIG=\$XHOSTP-pkg-config
PKG_CONFIG_SYSROOT_DIR=\$SYSROOT
PKG_CONFIG_LIBDIR=\$SYSROOT/usr/lib/pkgconfig:\$SYSROOT/usr/share/pkgconfig
PKG_CONFIG_PATH=\$PKG_CONFIG_LIBDIR
CFLAGS="-march=armv8-a+crc -mtune=\$CPU_TUNE -O2 -pipe \${CFLAGS:-}"
CXXFLAGS="-march=armv8-a+crc -mtune=\$CPU_TUNE -O2 -pipe \${CXXFLAGS:-}"
LDFLAGS="-Wl,-O1 \${LDFLAGS:-}"
DEVICE=$ROUX_XO_DEVICE
PLATFORM=unix
ARCH=arm64
XTOOL=$ROUX_XO_DIR
DESTDIR=\$SYSROOT
TOOLCHAIN_DIR=$ROUX_XO_ROOT
ARMABI=\$XHOSTP
CPP_FLAGS="--sysroot=\$SYSROOT -I\$SYSROOT/usr/include"
LD_FLAGS="-L\$SYSROOT/lib -L\$SYSROOT/usr/lib"
CPPFLAGS=\$CPP_FLAGS
CCFLAGS=\$CPP_FLAGS
INC_DIR=\$CPP_FLAGS
LIB_DIR=\$LD_FLAGS
PKG_CONF_PATH=\$XBIN/\$XHOSTP-pkg-config
SDL2CONFIG=\$SYSROOT/usr/bin/sdl2-config
FREETYPE_CONFIG=\$SYSROOT/usr/bin/freetype-config
ALSA_CFLAGS="-I\$SYSROOT/usr/include"
ALSA_LIBS="-L\$SYSROOT/usr/lib -lasound"
export DEVICE PLATFORM ARCH XTOOL DESTDIR TOOLCHAIN_DIR ARMABI CPP_FLAGS LD_FLAGS CPPFLAGS CCFLAGS INC_DIR LIB_DIR
export PKG_CONF_PATH SDL2CONFIG FREETYPE_CONFIG ALSA_CFLAGS ALSA_LIBS
export XHOSTP XHOST XBIN SYSROOT CPU_TUNE PATH CROSS_COMPILE CC CXX CPP AR NM RANLIB LD STRIP OBJCOPY
export PKG_CONFIG PKG_CONFIG_SYSROOT_DIR PKG_CONFIG_LIBDIR PKG_CONFIG_PATH CFLAGS CXXFLAGS LDFLAGS
ROUX_XO_ENV

	cat >"$ROUX_XO_DIR/$ROUX_XO_SOC-muos-cc.cmake" <<ROUX_XO_CMAKE
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR aarch64)
set(CMAKE_SYSROOT "$ROUX_XO_SYSROOT")
set(CMAKE_C_COMPILER "$ROUX_XO_BIN/$ROUX_TARGET-gcc")
set(CMAKE_CXX_COMPILER "$ROUX_XO_BIN/$ROUX_TARGET-g++")
set(CMAKE_AR "$ROUX_XO_BIN/$ROUX_TARGET-gcc-ar")
set(CMAKE_RANLIB "$ROUX_XO_BIN/$ROUX_TARGET-gcc-ranlib")
set(CMAKE_STRIP "$ROUX_XO_BIN/$ROUX_TARGET-strip")
set(CMAKE_C_FLAGS_INIT "-march=armv8-a+crc -mtune=$ROUX_XO_TUNE")
set(CMAKE_CXX_FLAGS_INIT "-march=armv8-a+crc -mtune=$ROUX_XO_TUNE")
set(CMAKE_FIND_ROOT_PATH "$ROUX_XO_SYSROOT")
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
set(ENV{PKG_CONFIG_SYSROOT_DIR} "$ROUX_XO_SYSROOT")
set(ENV{PKG_CONFIG_LIBDIR} "$ROUX_XO_SYSROOT/usr/lib/pkgconfig:$ROUX_XO_SYSROOT/usr/share/pkgconfig")
ROUX_XO_CMAKE
	ROUX_LOG "Wrote $ROUX_XO_DIR/$ROUX_XO_SOC-muos-cc.sh and .cmake"
}
