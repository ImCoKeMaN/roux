#!/bin/sh

ROUX_SET_PACKAGES() {
	ROUX_SET_FILE=$ROUX_ROOT/sets/$1.list
	[ -r "$ROUX_SET_FILE" ] || ROUX_DIE "No package set named $1 in sets"
	sed -e 's/#.*//' -e 's/[[:space:]]//g' "$ROUX_SET_FILE" | grep -v '^$'
}

ROUX_PRUNE_RUNTIME() {
	ROUX_PR_ROOT=$1
	rm -rf "$ROUX_PR_ROOT/usr/include" "$ROUX_PR_ROOT/usr/share/man" "$ROUX_PR_ROOT/usr/share/info" \
		"$ROUX_PR_ROOT/usr/share/doc" "$ROUX_PR_ROOT/usr/share/gtk-doc" "$ROUX_PR_ROOT/usr/share/aclocal" \
		"$ROUX_PR_ROOT/usr/share/bash-completion" "$ROUX_PR_ROOT/usr/share/zsh" "$ROUX_PR_ROOT/usr/share/gettext" \
		"$ROUX_PR_ROOT/usr/lib/pkgconfig" "$ROUX_PR_ROOT/usr/share/pkgconfig" "$ROUX_PR_ROOT/usr/lib/cmake" \
		"$ROUX_PR_ROOT/usr/libexec/installed-tests" "$ROUX_PR_ROOT/usr/share/installed-tests"
	find "$ROUX_PR_ROOT" \( -name '*.a' -o -name '*.la' -o -name '*.o' \) -type f -delete
	find "$ROUX_PR_ROOT" -depth -type d -empty -delete
}

ROUX_STRIP_RUNTIME() {
	find "$1" -type f ! -name '*.ko' ! -path '*/lib/firmware/*' ! -name '*.py' ! -name '*.lua' ! -name '*.conf' -print0 |
		xargs -0 -r -n 64 -P "$ROUX_JOBS" "$ROUX_TOOLCHAIN/bin/$ROUX_TARGET-strip" --strip-unneeded 2>/dev/null || :
}

ROUX_ROOTFS() {
	ROUX_RF_SET=$1
	ROUX_RF_ROOT=$(ROUX_ROOTFS_DIR "$ROUX_RF_SET")

	# shellcheck disable=SC2046
	ROUX_BUILD_MANY $(ROUX_SET_PACKAGES "$ROUX_RF_SET")

	ROUX_LOG "Assembling $ROUX_RF_SET"
	rm -rf "$ROUX_RF_ROOT"
	mkdir -p "$ROUX_RF_ROOT"

	for ROUX_RF_PKG in $(ROUX_SET_PACKAGES "$ROUX_RF_SET"); do
		(
			ROUX_LOAD_RECIPE "$ROUX_RF_PKG"
			[ -d "$PKG" ] || exit 0
			cp -a "$PKG/." "$ROUX_RF_ROOT/"
		)
	done

	ROUX_PRUNE_RUNTIME "$ROUX_RF_ROOT"
	ROUX_STRIP_RUNTIME "$ROUX_RF_ROOT"
	ROUX_LOG "Assembled $ROUX_RF_ROOT ($(du -sh "$ROUX_RF_ROOT" | cut -f 1))"
}

ROUX_ROOTFS_DIR() {
	if [ -n "$ROUX_PLATFORM" ]; then
		printf '%s/rootfs/%s' "$ROUX_PLATFORM_OUT" "$1"
	else
		printf '%s/rootfs/%s' "$ROUX_OUT" "$1"
	fi
}

ROUX_OVERLAY() {
	ROUX_OV_SET=$1
	ROUX_OV_TAR=$ROUX_OUT/$ROUX_OV_SET-${ROUX_PLATFORM:-$ROUX_ARCH}.tar.gz
	tar -C "$(ROUX_ROOTFS_DIR "$ROUX_OV_SET")" --owner=0 --group=0 -czf "$ROUX_OV_TAR" .
	ROUX_LOG "Packed $ROUX_OV_TAR"
}
