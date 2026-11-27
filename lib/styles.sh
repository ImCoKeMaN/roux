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
		make | custom | none) ;;
		*) ROUX_DIE "$NAME has an unknown style $STYLE" ;;
	esac
}

default_build() {
	case "$STYLE" in
		autotools) make -C "$OBJ" -j"$ROUX_JOBS" ;;
		meson | cmake) ninja -C "$OBJ" -j "$ROUX_JOBS" ;;
		make) make -C "$SRC" -j"$ROUX_JOBS" ;;
		custom | none) ;;
	esac
}

default_install() {
	ROUX_DEST=$(ROUX_DESTDIR)
	case "$STYLE" in
		autotools) make -C "$OBJ" DESTDIR="$ROUX_DEST" install ;;
		meson | cmake) DESTDIR="$ROUX_DEST" ninja -C "$OBJ" install ;;
		make) make -C "$SRC" DESTDIR="$ROUX_DEST" PREFIX=/usr install ;;
		custom | none) ;;
	esac
}
