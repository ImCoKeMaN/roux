#!/bin/sh

printf "\nMustardOS Boot DTB Patch Tool\n\n"

USAGE() {
	echo "Usage: $0 <target> <command> [arguments] [-y]"
	echo ""
	echo "Target is an image file or a block device, so the same command works"
	echo "against a downloaded image or a card that is already written."
	echo ""
	echo "Commands:"
	echo "  list                        Show the boot package items"
	echo "  get <node> <property>       Read a property from the packaged DTB"
	echo "  set <node> <property> <val> Write a string property and repack"
	echo "  setint <node> <prop> <val>  Write a numeric property and repack"
	echo "  enable <node>               Shorthand for: set <node> status okay"
	echo "  disable <node>              Shorthand for: set <node> status disabled"
	echo "  export <file>               Write the packaged DTB out as a file"
	echo "  backup <file>               Save the whole boot package to a file"
	echo "  restore <file>              Write a saved boot package back"
	echo ""
	echo "Options:"
	echo "  -y    Actually write. Without it nothing is written and the change"
	echo "        is only reported, which is the default on purpose."
	echo ""
	echo "Examples:"
	echo "  $0 MustardOS_TUI-BRICK-PRO.img list"
	echo "  $0 /dev/sdd get /soc@03000000/sdmmc@04022000 status"
	echo "  $0 /dev/sdd enable /soc@03000000/sdmmc@04022000 -y"
	echo ""
	exit 1
}

for CMD in dd od awk grep fdtget fdtput; do
	if ! command -v "$CMD" >/dev/null 2>&1; then
		printf "Error: Missing required command '%s'\n" "$CMD" >&2
		exit 1
	fi
done

set -e

# The word at this offset in the package header is a sum of every 32 bit word
# in the package, taken with the field itself holding the stamp below. Verified
# against dragonsecboot, which reproduces the same value when it packs.
PKG_MAGIC="sunxi-package"
PKG_SUM_OFF=20
PKG_STAMP=1594518585
PKG_ITEMS_OFF=32
PKG_LEN_OFF=36
PKG_ITEM_BASE=64
PKG_ITEM_STRIDE=368
PKG_ITEM_NAME_LEN=64

# The bootloader always sits ahead of the first partition, so there is no
# reason to read further in looking for it.
SEARCH_LIMIT=67108864

WRITE=0
TARGET=""
ARGS=""

for A in "$@"; do
	if [ "$A" = "-y" ]; then
		WRITE=1
	elif [ -z "$TARGET" ]; then
		TARGET="$A"
	else
		ARGS="$ARGS $A"
	fi
done

# shellcheck disable=SC2086
set -- $ARGS
ACTION="${1:-}"

if [ -z "$TARGET" ] || [ -z "$ACTION" ]; then USAGE; fi

if [ ! -e "$TARGET" ]; then
	printf "Error: Target '%s' not found\n" "$TARGET" >&2
	exit 1
fi

# Without this the reads below just come back empty and the failure reads as
# "no boot package found", which sends you looking in the wrong place.
if [ ! -r "$TARGET" ]; then
	printf "Error: Cannot read '%s'\n" "$TARGET" >&2
	if [ -b "$TARGET" ]; then
		printf "Block devices normally need sudo, or membership of the 'disk' group.\n\n" >&2
	fi
	exit 1
fi

TMP_DIR=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP_DIR"' EXIT INT TERM HUP

# A block device that is mounted is in use by something, and rewriting the
# bootloader underneath it is a good way to lose the card.
CHECK_TARGET_SAFE() {
	[ -b "$TARGET" ] || return 0

	# Reading a mounted card is harmless, so only writing is refused. That way
	# the state of a card can still be inspected without unmounting it first.
	if [ "$WRITE" -eq 0 ]; then
		return 0
	fi

	MOUNTED=$(grep "^$TARGET" /proc/mounts | awk '{ print $1 " on " $2 }' || true)
	if [ -n "$MOUNTED" ]; then
		printf "Error: '%s' has mounted partitions, unmount them first\n\n%s\n\n" "$TARGET" "$MOUNTED" >&2
		exit 1
	fi

	if [ ! -w "$TARGET" ]; then
		printf "Error: No write permission on '%s', try with sudo\n" "$TARGET" >&2
		exit 1
	fi
}

READ_U32() {
	od -An -tu4 -j "$1" -N 4 "$TARGET" 2>/dev/null | tr -d ' \n'
}

READ_STRING() {
	dd if="$TARGET" bs=1 skip="$1" count="$2" 2>/dev/null | tr -d '\000'
}

# Writes a 32 bit little endian value as four raw bytes. awk's %c is no use
# here because it encodes anything above 127 as UTF-8 and silently writes more
# bytes than asked for, which quietly corrupts the header.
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

# Sums every 32 bit word of a file, wrapping at 32 bits as the packer does.
WORD_SUM() {
	od -An -tu4 -v "$1" | awk '
		{ for (i = 1; i <= NF; i++) total = (total + $i) % 4294967296 }
		END { printf "%d", total }
	'
}

FIND_PACKAGE() {
	OFFSETS=$(dd if="$TARGET" bs=1M count=64 2>/dev/null |
		grep -aboF "$PKG_MAGIC" | cut -d: -f1 || true)

	for O in $OFFSETS; do
		[ "$O" -lt "$SEARCH_LIMIT" ] || continue
		[ $((O % 512)) -eq 0 ] || continue

		# A header carries a sane item count and a length that is a whole
		# number of sectors, which the same string in a stored file will not.
		PKG_BASE="$O"
		N=$(READ_U32 $((O + PKG_ITEMS_OFF)))
		L=$(READ_U32 $((O + PKG_LEN_OFF)))
		if [ -z "$N" ] || [ -z "$L" ]; then continue; fi
		if [ "$N" -lt 1 ] || [ "$N" -gt 16 ]; then continue; fi
		if [ "$L" -le 0 ] || [ $((L % 512)) -ne 0 ]; then continue; fi

		printf "%s" "$O"
		return 0
	done

	printf "Error: No boot package found in the first 64MB of '%s'\n" "$TARGET" >&2
	exit 1
}

LOAD_PACKAGE() {
	PKG_BASE=$(FIND_PACKAGE)
	PKG_ITEMS=$(READ_U32 $((PKG_BASE + PKG_ITEMS_OFF)))
	PKG_LEN=$(READ_U32 $((PKG_BASE + PKG_LEN_OFF)))

	printf "Boot package at offset 0x%x (sector %s), %s items, %s bytes\n" \
		"$PKG_BASE" "$((PKG_BASE / 512))" "$PKG_ITEMS" "$PKG_LEN"

	CHECK_EXISTING_SUM
	printf "\n"
}

# If the checksum as it stands does not add up then either this is not the
# layout we think it is or the card is already damaged. Either way, writing to
# it would be a guess, so stop. It also means a wrong offset in this script
# shows up here rather than after something has been written.
CHECK_EXISTING_SUM() {
	dd if="$TARGET" of="$TMP_DIR/original.bin" bs=512 \
		skip=$((PKG_BASE / 512)) count=$((PKG_LEN / 512)) 2>/dev/null

	STORED=$(od -An -tu4 -j "$PKG_SUM_OFF" -N 4 "$TMP_DIR/original.bin" | tr -d ' \n')
	WRITE_U32 "$PKG_STAMP" "$TMP_DIR/stamp.bin"
	dd if="$TMP_DIR/stamp.bin" of="$TMP_DIR/original.bin" bs=1 seek="$PKG_SUM_OFF" \
		conv=notrunc 2>/dev/null
	CALC=$(WORD_SUM "$TMP_DIR/original.bin")

	if [ "$STORED" = "$CALC" ]; then
		printf "Existing checksum 0x%08x verifies\n" "$STORED"
	else
		printf "\nError: Existing checksum is 0x%08x but the package sums to 0x%08x\n" \
			"$STORED" "$CALC" >&2
		printf "Refusing to modify a package that does not already verify.\n\n" >&2
		exit 1
	fi
}

# Walks the item table and leaves the wanted item's offset and length in
# ITEM_OFF and ITEM_LEN. Called with no name it prints the table instead.
FIND_ITEM() {
	WANTED="${1:-}"
	ITEM_OFF=""
	ITEM_LEN=""

	I=0
	while [ "$I" -lt "$PKG_ITEMS" ]; do
		B=$((PKG_BASE + PKG_ITEM_BASE + I * PKG_ITEM_STRIDE))
		NAME=$(READ_STRING "$B" "$PKG_ITEM_NAME_LEN")
		OFF=$(READ_U32 $((B + PKG_ITEM_NAME_LEN)))
		LEN=$(READ_U32 $((B + PKG_ITEM_NAME_LEN + 4)))

		if [ -z "$WANTED" ]; then
			printf "  %-12s offset 0x%-8x length 0x%-8x (%s bytes)\n" \
				"$NAME" "$OFF" "$LEN" "$LEN"
		elif [ "$NAME" = "$WANTED" ]; then
			ITEM_OFF="$OFF"
			ITEM_LEN="$LEN"
			ITEM_REC="$B"
		fi

		if [ "$OFF" -gt "${HIGHEST_OFF:-0}" ]; then
			HIGHEST_OFF="$OFF"
		fi

		I=$((I + 1))
	done

	if [ -n "$WANTED" ] && [ -z "$ITEM_OFF" ]; then
		printf "Error: No '%s' item in the boot package\n" "$WANTED" >&2
		exit 1
	fi
}

EXTRACT_DTB() {
	FIND_ITEM dtb
	dd if="$TARGET" of="$TMP_DIR/sunxi.fex" bs=1 \
		skip=$((PKG_BASE + ITEM_OFF)) count="$ITEM_LEN" 2>/dev/null
}

# Rebuilds the package around a modified DTB and puts the checksum right.
REPACK() {
	dd if="$TARGET" of="$TMP_DIR/package.bin" bs=512 \
		skip=$((PKG_BASE / 512)) count=$((PKG_LEN / 512)) 2>/dev/null

	NEW_LEN=$(wc -c <"$TMP_DIR/sunxi.fex")
	SLOT_LEN="$ITEM_LEN"

	# A longer value makes the blob bigger. The package is padded out to a
	# round size, so a last item can grow into that padding, but anything
	# earlier would shift every item after it and is refused instead.
	if [ "$NEW_LEN" -gt "$ITEM_LEN" ]; then
		if [ "$ITEM_OFF" -ne "$HIGHEST_OFF" ]; then
			printf "Error: DTB grew to %s bytes and it is not the last item, so it cannot expand\n" \
				"$NEW_LEN" >&2
			exit 1
		fi

		AVAILABLE=$((PKG_LEN - ITEM_OFF))
		if [ "$NEW_LEN" -gt "$AVAILABLE" ]; then
			printf "Error: DTB grew to %s bytes, only %s available before the end of the package\n" \
				"$NEW_LEN" "$AVAILABLE" >&2
			exit 1
		fi

		printf "DTB grew from %s to %s bytes, expanding into %s bytes of padding\n" \
			"$ITEM_LEN" "$NEW_LEN" "$AVAILABLE"

		WRITE_U32 "$NEW_LEN" "$TMP_DIR/itemlen.bin"
		dd if="$TMP_DIR/itemlen.bin" of="$TMP_DIR/package.bin" bs=1 \
			seek=$((ITEM_REC - PKG_BASE + PKG_ITEM_NAME_LEN + 4)) conv=notrunc 2>/dev/null

		SLOT_LEN="$AVAILABLE"
	fi

	# Cleared first so nothing of the previous blob is left trailing behind
	# the new one.
	dd if=/dev/zero of="$TMP_DIR/package.bin" bs=1 seek="$ITEM_OFF" \
		count="$SLOT_LEN" conv=notrunc 2>/dev/null
	dd if="$TMP_DIR/sunxi.fex" of="$TMP_DIR/package.bin" bs=1 seek="$ITEM_OFF" \
		conv=notrunc 2>/dev/null

	WRITE_U32 "$PKG_STAMP" "$TMP_DIR/stamp.bin"
	dd if="$TMP_DIR/stamp.bin" of="$TMP_DIR/package.bin" bs=1 seek="$PKG_SUM_OFF" \
		conv=notrunc 2>/dev/null

	SUM=$(WORD_SUM "$TMP_DIR/package.bin")
	WRITE_U32 "$SUM" "$TMP_DIR/sum.bin"
	dd if="$TMP_DIR/sum.bin" of="$TMP_DIR/package.bin" bs=1 seek="$PKG_SUM_OFF" \
		conv=notrunc 2>/dev/null

	printf "Checksum recalculated as 0x%08x\n" "$SUM"
}

WRITE_PACKAGE() {
	if [ "$WRITE" -eq 0 ]; then
		printf "\nDry run, nothing written. Repeat with -y to apply it.\n\n"
		return 0
	fi

	# The package start is checked to be sector aligned when it is found, so
	# this seeks in whole sectors. Byte seeking a megabyte takes an age.
	dd if="$TMP_DIR/package.bin" of="$TARGET" bs=512 seek=$((PKG_BASE / 512)) \
		conv=notrunc,fsync 2>/dev/null
	sync

	VERIFY
}

VERIFY() {
	dd if="$TARGET" of="$TMP_DIR/check.bin" bs=512 \
		skip=$((PKG_BASE / 512)) count=$((PKG_LEN / 512)) 2>/dev/null

	STORED=$(od -An -tu4 -j "$PKG_SUM_OFF" -N 4 "$TMP_DIR/check.bin" | tr -d ' \n')
	dd if="$TMP_DIR/stamp.bin" of="$TMP_DIR/check.bin" bs=1 seek="$PKG_SUM_OFF" \
		conv=notrunc 2>/dev/null
	CALC=$(WORD_SUM "$TMP_DIR/check.bin")

	if [ "$STORED" = "$CALC" ]; then
		printf "\nWritten and verified, checksum on the target reads 0x%08x\n\n" "$STORED"
	else
		printf "\nError: Checksum on the target is 0x%08x but should be 0x%08x\n" \
			"$STORED" "$CALC" >&2
		printf "Do not boot this card. Restore a backup before using it.\n\n" >&2
		exit 1
	fi
}

CHECK_TARGET_SAFE
LOAD_PACKAGE

case "$ACTION" in
	list)
		FIND_ITEM
		printf "\n"
		;;
	get)
		if [ -z "${2:-}" ] || [ -z "${3:-}" ]; then USAGE; fi
		EXTRACT_DTB
		printf "%s %s = %s\n\n" "$2" "$3" "$(fdtget -t s "$TMP_DIR/sunxi.fex" "$2" "$3" 2>/dev/null || echo "<not present>")"
		;;
	export)
		if [ -z "${2:-}" ]; then USAGE; fi
		EXTRACT_DTB
		cp "$TMP_DIR/sunxi.fex" "$2"
		printf "DTB written to '%s'\n\n" "$2"
		;;
	backup)
		if [ -z "${2:-}" ]; then USAGE; fi
		dd if="$TARGET" of="$2" bs=512 \
			skip=$((PKG_BASE / 512)) count=$((PKG_LEN / 512)) 2>/dev/null
		printf "Boot package saved to '%s'\n\n" "$2"
		;;
	restore)
		if [ -z "${2:-}" ]; then USAGE; fi
		[ -f "$2" ] || {
			printf "Error: '%s' not found\n" "$2" >&2
			exit 1
		}
		SAVED_LEN=$(wc -c <"$2")
		[ "$SAVED_LEN" -eq "$PKG_LEN" ] || {
			printf "Error: '%s' is %s bytes, the package is %s\n" "$2" "$SAVED_LEN" "$PKG_LEN" >&2
			exit 1
		}
		cp "$2" "$TMP_DIR/package.bin"
		WRITE_U32 "$PKG_STAMP" "$TMP_DIR/stamp.bin"
		printf "Restoring saved boot package\n"
		WRITE_PACKAGE
		;;
	set | setint | enable | disable)
		case "$ACTION" in
			enable)
				NODE="${2:-}"
				PROP="status"
				VALUE="okay"
				;;
			disable)
				NODE="${2:-}"
				PROP="status"
				VALUE="disabled"
				;;
			*)
				NODE="${2:-}"
				PROP="${3:-}"
				VALUE="${4:-}"
				;;
		esac

		if [ -z "$NODE" ] || [ -z "$PROP" ] || [ -z "$VALUE" ]; then USAGE; fi

		EXTRACT_DTB
		FIND_ITEM dtb

		if [ "$ACTION" = "setint" ]; then
			FDT_TYPE="u"
		else
			FDT_TYPE="s"
		fi

		BEFORE=$(fdtget -t "$FDT_TYPE" "$TMP_DIR/sunxi.fex" "$NODE" "$PROP" 2>/dev/null || echo "<not present>")
		if [ "$BEFORE" = "$VALUE" ]; then
			printf "%s %s is already '%s', nothing to do\n\n" "$NODE" "$PROP" "$VALUE"
			exit 0
		fi

		fdtput -t "$FDT_TYPE" "$TMP_DIR/sunxi.fex" "$NODE" "$PROP" "$VALUE" || {
			printf "Error: Could not set %s on '%s'\n" "$PROP" "$NODE" >&2
			exit 1
		}

		AFTER=$(fdtget -t "$FDT_TYPE" "$TMP_DIR/sunxi.fex" "$NODE" "$PROP" 2>/dev/null)
		printf "%s %s: '%s' becomes '%s'\n" "$NODE" "$PROP" "$BEFORE" "$AFTER"

		REPACK
		WRITE_PACKAGE
		;;
	*) USAGE ;;
esac
