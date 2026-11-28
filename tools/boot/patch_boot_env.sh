#!/bin/sh

printf "\nMustardOS Boot Environment Tool\n\n"

USAGE() {
	echo "Usage: $0 <target> <command> [arguments] [-y]"
	echo ""
	echo "Reads and writes the u-boot environment on an image or a card."
	echo "Both the environment and its redundant copy are kept in step."
	echo ""
	echo "Commands:"
	echo "  list                    Show every variable"
	echo "  get <name>              Show one variable"
	echo "  set <name> <value>      Set one variable"
	echo "  backup <file>           Save the environment to a file"
	echo "  restore <file>          Write a saved environment back"
	echo ""
	echo "Options:"
	echo "  -y    Actually write. Without it nothing is written."
	echo ""
	echo "Examples:"
	echo "  $0 /dev/sdd list"
	echo "  $0 /dev/sdd get boot_normal"
	echo "  $0 /dev/sdd set boot_normal 'mmc dev 0;mmc read 45000000 12000 7800;bootm 45000000' -y"
	echo ""
	exit 1
}

for CMD in dd od awk grep gzip tr; do
	if ! command -v "$CMD" >/dev/null 2>&1; then
		printf "Error: Missing required command '%s'\n" "$CMD" >&2
		exit 1
	fi
done

set -e

# A redundant u-boot environment: a CRC32 of everything after the flag byte,
# then the flag, then null separated name=value pairs padded out with zeros.
ENV_SIZE=131072
# Two shapes exist. The redundant one has a flag byte after the checksum, the
# plain one does not, so the header is five bytes or four. Which is in use is
# worked out from whichever makes the stored checksum agree.
ENV_HEAD=5
# The environment sits well past the bootloader on some layouts - the H700
# images keep it at 76MB - so the window has to cover the whole area before
# the root filesystem, not just the first 64MB.
SEARCH_LIMIT=268435456

WRITE=0
TARGET=""
ARGS=""

for A in "$@"; do
	if [ "$A" = "-y" ]; then
		WRITE=1
	elif [ -z "$TARGET" ]; then
		TARGET="$A"
	else
		ARGS="$ARGS
$A"
	fi
done

OLD_IFS="$IFS"
IFS='
'
# shellcheck disable=SC2086
set -- $ARGS
IFS="$OLD_IFS"

ACTION="${1:-}"

if [ -z "$TARGET" ] || [ -z "$ACTION" ]; then USAGE; fi

if [ ! -e "$TARGET" ]; then
	printf "Error: Target '%s' not found\n" "$TARGET" >&2
	exit 1
fi

if [ ! -r "$TARGET" ]; then
	printf "Error: Cannot read '%s'\n" "$TARGET" >&2
	if [ -b "$TARGET" ]; then
		printf "Block devices normally need sudo, or membership of the 'disk' group.\n\n" >&2
	fi
	exit 1
fi

TMP_DIR=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP_DIR"' EXIT INT TERM HUP

if [ -b "$TARGET" ] && [ "$WRITE" -eq 1 ]; then
	MOUNTED=$(grep "^$TARGET" /proc/mounts | awk '{ print $1 " on " $2 }' || true)
	if [ -n "$MOUNTED" ]; then
		printf "Error: '%s' has mounted partitions, unmount them first\n\n%s\n\n" "$TARGET" "$MOUNTED" >&2
		exit 1
	fi
	if [ ! -w "$TARGET" ]; then
		printf "Error: No write permission on '%s', try with sudo\n" "$TARGET" >&2
		exit 1
	fi
fi

# gzip records a CRC32 of what it compressed in the last eight bytes of its
# output, which saves carrying an implementation around in here.
CRC32() {
	gzip -c -n "$1" | tail -c 8 | od -An -tx1 -N 4 | awk '
		{ printf "%s%s%s%s", $4, $3, $2, $1 }
	'
}

READ_U32_HEX() {
	od -An -tx1 -j "$1" -N 4 "$2" | awk '{ printf "%s%s%s%s", $4, $3, $2, $1 }'
}

WRITE_U32() {
	VALUE="$1"
	OUT="$2"

	: >"$OUT"
	I=0
	while [ "$I" -lt 4 ]; do
		BYTE=$((VALUE % 256))
		VALUE=$((VALUE / 256))
		# shellcheck disable=SC2059
		printf "\\$(printf '%03o' "$BYTE")" >>"$OUT"
		I=$((I + 1))
	done
}

# The environment is found by looking for a variable that is always in it and
# then testing the sector boundaries just before, since the environment starts
# at the beginning of its partition. A candidate is only accepted when its
# stored CRC agrees, so there is no guessing involved.
FIND_ENVIRONMENTS() {
	HITS=$(dd if="$TARGET" bs=1M count=256 2>/dev/null |
		grep -aboF "bootcmd=" | cut -d: -f1 || true)

	FOUND=""
	for H in $HITS; do
		[ "$H" -lt "$SEARCH_LIMIT" ] || continue

		BASE=$((H - H % 512))
		TRIES=0
		while [ "$TRIES" -lt 8 ] && [ "$BASE" -ge 0 ]; do
			if CHECK_ENV "$BASE"; then
				case " $FOUND " in
					*" $BASE "*) ;;
					*) FOUND="$FOUND $BASE" ;;
				esac
				break
			fi
			BASE=$((BASE - 512))
			TRIES=$((TRIES + 1))
		done
	done

	if [ -z "$FOUND" ]; then
		printf "Error: No u-boot environment found in the first 256MB of '%s'\n" "$TARGET" >&2
		exit 1
	fi

	printf "%s" "$FOUND"
}

CHECK_ENV() {
	dd if="$TARGET" of="$TMP_DIR/cand.bin" bs=512 \
		skip=$(($1 / 512)) count=$((ENV_SIZE / 512)) 2>/dev/null

	[ "$(wc -c <"$TMP_DIR/cand.bin")" -eq "$ENV_SIZE" ] || return 1

	STORED=$(READ_U32_HEX 0 "$TMP_DIR/cand.bin")

	for TRY_HEAD in 5 4; do
		dd if="$TMP_DIR/cand.bin" of="$TMP_DIR/cand_data.bin" bs=1 \
			skip="$TRY_HEAD" 2>/dev/null
		if [ "$STORED" = "$(CRC32 "$TMP_DIR/cand_data.bin")" ]; then
			ENV_HEAD="$TRY_HEAD"
			return 0
		fi
	done

	return 1
}

LOAD_ENV() {
	ENV_BASES=$(FIND_ENVIRONMENTS)

	COUNT=0
	for B in $ENV_BASES; do
		COUNT=$((COUNT + 1))
		printf "Environment %s at offset 0x%x (sector %s), checksum verifies\n" \
			"$COUNT" "$B" "$((B / 512))"
	done

	PRIMARY=$(printf "%s" "$ENV_BASES" | awk '{ print $1 }')

	# FIND_ENVIRONMENTS runs in a command substitution, so the header size it
	# worked out was set in a subshell and lost. Redo the check here, in this
	# shell, or the environment gets rebuilt with the wrong header.
	CHECK_ENV "$PRIMARY" || {
		printf "Error: Environment at 0x%x stopped verifying\n" "$PRIMARY" >&2
		exit 1
	}

	dd if="$TARGET" of="$TMP_DIR/env.bin" bs=512 \
		skip=$((PRIMARY / 512)) count=$((ENV_SIZE / 512)) 2>/dev/null

	# Turn the null separated pairs into lines so the shell can work with them.
	printf "Header is %s bytes, %s\n\n" "$ENV_HEAD" \
		"$([ "$ENV_HEAD" -eq 5 ] && echo "redundant format" || echo "plain format")"

	dd if="$TMP_DIR/env.bin" bs=1 skip="$ENV_HEAD" 2>/dev/null |
		tr '\000' '\n' | awk 'NF' >"$TMP_DIR/pairs.txt"
}

BUILD_ENV() {
	# Pairs back to null separated, then the terminator, then zero padding out
	# to the full size so the checksum covers a predictable block.
	awk 'NF { printf "%s%c", $0, 0 }' "$TMP_DIR/pairs.txt" >"$TMP_DIR/data.bin"
	printf '\000' >>"$TMP_DIR/data.bin"

	DATA_LEN=$(wc -c <"$TMP_DIR/data.bin")
	PAD=$((ENV_SIZE - ENV_HEAD - DATA_LEN))

	if [ "$PAD" -lt 0 ]; then
		printf "Error: Environment is %s bytes too big to fit\n" "$((0 - PAD))" >&2
		exit 1
	fi

	dd if=/dev/zero bs=1 count="$PAD" 2>/dev/null >>"$TMP_DIR/data.bin"

	CALC=$(CRC32 "$TMP_DIR/data.bin")
	WRITE_U32 "$((0x$CALC))" "$TMP_DIR/crc.bin"

	if [ "$ENV_HEAD" -eq 5 ]; then
		FLAG=$(od -An -tu1 -j 4 -N 1 "$TMP_DIR/env.bin" | tr -d ' \n')
		# shellcheck disable=SC2059
		printf "\\$(printf '%03o' "$FLAG")" >"$TMP_DIR/flag.bin"
	else
		: >"$TMP_DIR/flag.bin"
	fi

	cat "$TMP_DIR/crc.bin" "$TMP_DIR/flag.bin" "$TMP_DIR/data.bin" >"$TMP_DIR/new_env.bin"

	NEW_SIZE=$(wc -c <"$TMP_DIR/new_env.bin")
	if [ "$NEW_SIZE" -ne "$ENV_SIZE" ]; then
		printf "Error: Rebuilt environment is %s bytes, expected %s\n" "$NEW_SIZE" "$ENV_SIZE" >&2
		exit 1
	fi

	printf "Checksum recalculated as 0x%s\n" "$CALC"
}

WRITE_ENV() {
	if [ "$WRITE" -eq 0 ]; then
		printf "\nDry run, nothing written. Repeat with -y to apply it.\n\n"
		return 0
	fi

	for B in $ENV_BASES; do
		dd if="$TMP_DIR/new_env.bin" of="$TARGET" bs=512 seek=$((B / 512)) \
			conv=notrunc,fsync 2>/dev/null
		printf "Written to offset 0x%x\n" "$B"
	done
	sync

	for B in $ENV_BASES; do
		if CHECK_ENV "$B"; then
			printf "Verified at offset 0x%x\n" "$B"
		else
			printf "\nError: Environment at 0x%x does not verify after writing\n" "$B" >&2
			printf "Do not boot this card. Restore a backup before using it.\n\n" >&2
			exit 1
		fi
	done
	printf "\n"
}

LOAD_ENV

case "$ACTION" in
	list)
		sort "$TMP_DIR/pairs.txt" | sed 's/^/  /'
		printf "\n"
		;;
	get)
		if [ -z "${2:-}" ]; then USAGE; fi
		VALUE=$(awk -v k="$2=" 'index($0, k) == 1 { print substr($0, length(k) + 1) }' "$TMP_DIR/pairs.txt")
		if [ -z "$VALUE" ]; then
			printf "%s is not set\n\n" "$2"
		else
			printf "%s=%s\n\n" "$2" "$VALUE"
		fi
		;;
	set)
		if [ -z "${2:-}" ] || [ -z "${3:-}" ]; then USAGE; fi

		BEFORE=$(awk -v k="$2=" 'index($0, k) == 1 { print substr($0, length(k) + 1) }' "$TMP_DIR/pairs.txt")
		printf "  was: %s=%s\n" "$2" "$BEFORE"
		printf "  now: %s=%s\n\n" "$2" "$3"

		awk -v k="$2=" 'index($0, k) != 1' "$TMP_DIR/pairs.txt" >"$TMP_DIR/pairs.new"
		printf "%s=%s\n" "$2" "$3" >>"$TMP_DIR/pairs.new"
		mv "$TMP_DIR/pairs.new" "$TMP_DIR/pairs.txt"

		BUILD_ENV
		WRITE_ENV
		;;
	backup)
		if [ -z "${2:-}" ]; then USAGE; fi
		cp "$TMP_DIR/env.bin" "$2"
		printf "Environment saved to '%s'\n\n" "$2"
		;;
	restore)
		if [ -z "${2:-}" ]; then USAGE; fi
		[ -f "$2" ] || {
			printf "Error: '%s' not found\n" "$2" >&2
			exit 1
		}
		SAVED=$(wc -c <"$2")
		[ "$SAVED" -eq "$ENV_SIZE" ] || {
			printf "Error: '%s' is %s bytes, expected %s\n" "$2" "$SAVED" "$ENV_SIZE" >&2
			exit 1
		}
		cp "$2" "$TMP_DIR/new_env.bin"
		printf "Restoring saved environment\n"
		WRITE_ENV
		;;
	*) USAGE ;;
esac
