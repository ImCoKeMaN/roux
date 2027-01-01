#!/bin/sh

. /opt/muos/script/var/ui.sh

WANT="@VERSION@"
BUILDS="@BUILDS@"
HAVE="$(cat /opt/muos/config/system/version)"
BUILD="$(cat /opt/muos/config/system/build)"
DEVICE="$(cat /opt/muos/device/config/board/name)"
HOLD="/opt/muos/update/hold"
KEEP="/opt/muxtmp"
IN_USE=" $(readlink -f /proc/1/exe) $(cat /sys/block/loop*/loop/backing_file 2>/dev/null | tr '\n' ' ')"
IN_USE="$IN_USE$(cat /proc/[0-9]*/maps 2>/dev/null | awk '$6 ~ /\.so/ && !seen[$6]++ { printf "%s ", $6 }')"
MACHINE="$(uname -m)"
case "$MACHINE" in armv*) MACHINE=arm ;; esac

trap 'rm -rf "$HOLD"' EXIT

VERSION_NAME() {
	printf '%s' "$1" | tr '_' ' ' | awk '{ for (i = 2; i <= NF; i++) $i = substr($i, 1, 1) tolower(substr($i, 2)); print }'
}

REFUSE() {
	TASK_DETAIL "$1"
	TASK_PROMPT update_refused choice "Nope" "$1" "OK" "OK" >/dev/null
	TASK_ERROR "update_refused" "$1"
	exit 3
}

PLACE() {
	mkdir -p "${2%/*}" && mv -f "$1" "$2.update" || return 1
	case "$IN_USE" in *" $2 "*) mkdir -p "$KEEP" && ln -f "$2" "$KEEP/${2##*/}" ;; esac
	case "$2" in
		/mnt/*) /opt/muos/script/system/replace.sh "$2.update" "$2" ;;
		*) mv -f "$2.update" "$2" ;;
	esac
}

INSTALL_PART() {
	[ ! -f "$1/files.tar.xz" ] || xz -dc "$1/files.tar.xz" | tar -xf - -C "$1/root" || return 1
	cd "$1/root" && find . -type f >"$HOLD/files" || return 1

	while IFS= read -r FILE; do
		FILE="${FILE#./}"
		DEST="/$FILE"
		[ -e "$DEST" ] || [ ! -f "$1/partial" ] || grep -qsxF "$FILE" "$1/new" || continue
		PLACE "$FILE" "$DEST" || {
			rm -f "$DEST.update"
			return 1
		}
	done <"$HOLD/files"

	[ ! -f "$1/links" ] || while IFS="$(printf '\t')" read -r TARGET FILE; do
		DEST="/$FILE"
		cd "${DEST%/*}" 2>/dev/null && [ -e "$TARGET" ] || continue
		ln -sfn "$TARGET" "$DEST" || return 1
	done <"$1/links"

	[ ! -f "$1/script.sh" ] || sh "$1/script.sh"
}

[ "$HAVE" = "$WANT" ] ||
	REFUSE "This update is for $(VERSION_NAME "$WANT"). This device has $(VERSION_NAME "$HAVE"), so nothing was changed."
case " ${BUILDS:-$BUILD} " in
	*" $BUILD "*) ;;
	*) REFUSE "This update is for build ${BUILDS%% *}. This device has build $BUILD, so nothing was changed." ;;
esac

PARTS=""
for PART in "$HOLD/$MACHINE" "$HOLD/$MACHINE"-*; do
	[ -d "$PART/root" ] || continue
	[ ! -f "$PART/devices" ] || grep -qxF "$DEVICE" "$PART/devices" || continue
	PARTS="$PARTS $PART"
done
[ -n "$PARTS" ] || REFUSE "This update is for a different device, so nothing was changed."

for PART in $PARTS; do
	INSTALL_PART "$PART" || exit 1
done

TASK_DETAIL "The device will reboot in a few seconds"
cd / || exit 1
setsid sh -c '
	while kill -0 "$1" 2>/dev/null; do sleep 1; done
	for EXE in /proc/[0-9]*/exe; do
		case "$(readlink "$EXE")" in
			/opt/muos/frontend/daemon/*" (deleted)") PID="${EXE%/exe}" && kill "${PID#/proc/}" ;;
		esac
	done
	exec /opt/muos/script/mux/quit.sh reboot frontend 3
' sh "$PPID" </dev/null >/dev/null 2>&1 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&- &
