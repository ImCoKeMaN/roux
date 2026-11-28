#!/bin/sh

printf "\nMustardOS Boot Kernel Patch Tool\n\n"

USAGE() {
	echo "Usage: $0 <target> <command> [arguments] [-y]"
	echo ""
	echo "Reads and patches the kernel inside the Android boot image on an"
	echo "image file or a card. The boot image checksum is kept correct."
	echo ""
	echo "Commands:"
	echo "  info                              Show the boot image header"
	echo "  get <offset> <length>             Read bytes from the kernel, in hex"
	echo "  poke <offset> <expect> <new>      Replace bytes, only if they match"
	echo "  blit <offset> <file> <expect>     Write a file at an offset, first"
	echo "                                    bytes must match <expect> first"
	echo "  backup <file>                     Save the whole boot partition"
	echo "  restore <file>                    Write a saved boot partition back"
	echo ""
	echo "Offsets are into the kernel image and may be decimal or 0x hex."
	echo "Expected and replacement bytes are hex, of equal length, so a patch"
	echo "can never change the size of anything."
	echo ""
	echo "Example, turning a 'mov w1, #14' into a 'mov w1, #0':"
	echo "  $0 /dev/sdd poke 0x27a098 c1018052 01008052 -y"
	echo ""
	exit 1
}

for CMD in dd od awk partx sha1sum printf; do
	if ! command -v "$CMD" >/dev/null 2>&1; then
		printf "Error: Missing required command '%s'\n" "$CMD" >&2
		exit 1
	fi
done

set -e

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

READ_U32() {
	od -An -tu4 -j "$1" -N 4 "$2" | tr -d ' \n'
}

# The boot partition is found by name rather than assumed, so this works on
# whichever device the card happens to be.
LOAD_BOOT() {
	PART_LINE=$(partx -o START,SECTORS,NAME --pairs "$TARGET" 2>/dev/null |
		grep 'NAME="boot"' | head -1)

	if [ -z "$PART_LINE" ]; then
		printf "Error: No partition named 'boot' on '%s'\n" "$TARGET" >&2
		exit 1
	fi

	PART_START=$(printf "%s" "$PART_LINE" | sed 's/.*START="\([0-9]*\)".*/\1/')
	PART_COUNT=$(printf "%s" "$PART_LINE" | sed 's/.*SECTORS="\([0-9]*\)".*/\1/')

	dd if="$TARGET" of="$TMP_DIR/boot.img" bs=512 \
		skip="$PART_START" count="$PART_COUNT" 2>/dev/null

	MAGIC=$(dd if="$TMP_DIR/boot.img" bs=1 count=8 2>/dev/null)
	if [ "$MAGIC" != "ANDROID!" ]; then
		printf "Error: No Android boot image on the 'boot' partition\n" >&2
		exit 1
	fi

	KERNEL_SIZE=$(READ_U32 8 "$TMP_DIR/boot.img")
	RAMDISK_SIZE=$(READ_U32 16 "$TMP_DIR/boot.img")
	SECOND_SIZE=$(READ_U32 24 "$TMP_DIR/boot.img")
	PAGE_SIZE=$(READ_U32 36 "$TMP_DIR/boot.img")

	KERNEL_OFF="$PAGE_SIZE"
	RAMDISK_OFF=$((KERNEL_OFF + (KERNEL_SIZE + PAGE_SIZE - 1) / PAGE_SIZE * PAGE_SIZE))
	SECOND_OFF=$((RAMDISK_OFF + (RAMDISK_SIZE + PAGE_SIZE - 1) / PAGE_SIZE * PAGE_SIZE))

	printf "Boot partition at sector %s, %s sectors\n" "$PART_START" "$PART_COUNT"
	printf "  page %s, kernel %s, ramdisk %s, second %s\n\n" \
		"$PAGE_SIZE" "$KERNEL_SIZE" "$RAMDISK_SIZE" "$SECOND_SIZE"
}

# The header holds a SHA1 over each part and its length. Nothing else in the
# image has to change, but leaving this stale would be sloppy at best and
# refused by a bootloader that checks it at worst.
REBUILD_ID() {
	dd if="$TMP_DIR/boot.img" of="$TMP_DIR/kernel.bin" bs=1 \
		skip="$KERNEL_OFF" count="$KERNEL_SIZE" 2>/dev/null
	dd if="$TMP_DIR/boot.img" of="$TMP_DIR/ramdisk.bin" bs=1 \
		skip="$RAMDISK_OFF" count="$RAMDISK_SIZE" 2>/dev/null
	if [ "$SECOND_SIZE" -gt 0 ]; then
		dd if="$TMP_DIR/boot.img" of="$TMP_DIR/second.bin" bs=1 \
			skip="$SECOND_OFF" count="$SECOND_SIZE" 2>/dev/null
	else
		: >"$TMP_DIR/second.bin"
	fi

	: >"$TMP_DIR/sha_input.bin"
	for PART in kernel ramdisk second; do
		case "$PART" in
			kernel) SZ="$KERNEL_SIZE" ;;
			ramdisk) SZ="$RAMDISK_SIZE" ;;
			second) SZ="$SECOND_SIZE" ;;
		esac
		cat "$TMP_DIR/$PART.bin" >>"$TMP_DIR/sha_input.bin"
		WRITE_U32 "$SZ" "$TMP_DIR/size.bin"
		cat "$TMP_DIR/size.bin" >>"$TMP_DIR/sha_input.bin"
	done

	NEW_ID=$(sha1sum "$TMP_DIR/sha_input.bin" | cut -d' ' -f1)
	printf "  boot image checksum is now %s\n" "$NEW_ID"

	printf "%s" "$NEW_ID" | sed 's/\(..\)/\1 /g' | tr ' ' '\n' | awk 'NF' >"$TMP_DIR/id.txt"
	: >"$TMP_DIR/id.bin"
	while read -r BYTE; do
		# shellcheck disable=SC2059
		printf "\\$(printf '%03o' "$((0x$BYTE))")" >>"$TMP_DIR/id.bin"
	done <"$TMP_DIR/id.txt"

	dd if="$TMP_DIR/id.bin" of="$TMP_DIR/boot.img" bs=1 seek=576 conv=notrunc 2>/dev/null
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

HEX_AT() {
	dd if="$TMP_DIR/boot.img" bs=1 skip=$((KERNEL_OFF + $1)) count="$2" 2>/dev/null |
		od -An -tx1 -v | tr -d ' \n'
}

LOAD_BOOT

case "$ACTION" in
	info)
		printf "  kernel offset in image : %s\n" "$KERNEL_OFF"
		printf "  header checksum        : %s\n\n" \
			"$(dd if="$TMP_DIR/boot.img" bs=1 skip=576 count=20 2>/dev/null | od -An -tx1 -v | tr -d ' \n')"
		;;
	get)
		if [ -z "${2:-}" ] || [ -z "${3:-}" ]; then USAGE; fi
		OFFSET=$(($2))
		printf "kernel+0x%x: %s\n\n" "$OFFSET" "$(HEX_AT "$OFFSET" "$(($3))")"
		;;
	poke)
		if [ -z "${2:-}" ] || [ -z "${3:-}" ] || [ -z "${4:-}" ]; then USAGE; fi
		OFFSET=$(($2))
		EXPECT="$3"
		NEW="$4"

		if [ "${#EXPECT}" -ne "${#NEW}" ]; then
			printf "Error: Expected and replacement bytes differ in length\n" >&2
			exit 1
		fi

		NBYTES=$((${#EXPECT} / 2))
		CURRENT=$(HEX_AT "$OFFSET" "$NBYTES")

		if [ "$CURRENT" != "$EXPECT" ]; then
			printf "Error: kernel+0x%x holds %s, not the expected %s\n" "$OFFSET" "$CURRENT" "$EXPECT" >&2
			printf "This is not the kernel this patch was made for. Nothing written.\n\n" >&2
			exit 1
		fi

		printf "kernel+0x%x: %s becomes %s\n" "$OFFSET" "$CURRENT" "$NEW"

		printf "%s" "$NEW" | sed 's/\(..\)/\1 /g' | tr ' ' '\n' | awk 'NF' >"$TMP_DIR/new.txt"
		: >"$TMP_DIR/new.bin"
		while read -r BYTE; do
			# shellcheck disable=SC2059
			printf "\\$(printf '%03o' "$((0x$BYTE))")" >>"$TMP_DIR/new.bin"
		done <"$TMP_DIR/new.txt"

		dd if="$TMP_DIR/new.bin" of="$TMP_DIR/boot.img" bs=1 \
			seek=$((KERNEL_OFF + OFFSET)) conv=notrunc 2>/dev/null

		AFTER=$(HEX_AT "$OFFSET" "$NBYTES")
		if [ "$AFTER" != "$NEW" ]; then
			printf "Error: Patch did not take, kernel+0x%x reads %s\n" "$OFFSET" "$AFTER" >&2
			exit 1
		fi

		REBUILD_ID

		if [ "$WRITE" -eq 0 ]; then
			printf "\nDry run, nothing written. Repeat with -y to apply it.\n\n"
			exit 0
		fi

		dd if="$TMP_DIR/boot.img" of="$TARGET" bs=512 seek="$PART_START" \
			conv=notrunc,fsync 2>/dev/null
		sync

		dd if="$TARGET" of="$TMP_DIR/verify.img" bs=512 \
			skip="$PART_START" count="$PART_COUNT" 2>/dev/null
		if cmp -s "$TMP_DIR/boot.img" "$TMP_DIR/verify.img"; then
			printf "\nWritten and verified\n\n"
		else
			printf "\nError: The boot partition does not read back as written\n" >&2
			exit 1
		fi
		;;
	blit)
		if [ -z "${2:-}" ] || [ -z "${3:-}" ] || [ -z "${4:-}" ]; then USAGE; fi
		OFFSET=$(($2))
		BLOB="$3"
		EXPECT="$4"

		[ -f "$BLOB" ] || {
			printf "Error: '%s' not found\n" "$BLOB" >&2
			exit 1
		}

		NBYTES=$((${#EXPECT} / 2))
		CURRENT=$(HEX_AT "$OFFSET" "$NBYTES")
		if [ "$CURRENT" != "$EXPECT" ]; then
			printf "Error: kernel+0x%x holds %s, not the expected %s\n" "$OFFSET" "$CURRENT" "$EXPECT" >&2
			printf "This is not the kernel this patch was made for. Nothing written.\n\n" >&2
			exit 1
		fi

		BLOB_LEN=$(wc -c <"$BLOB")
		printf "kernel+0x%x: writing %s bytes from %s\n" "$OFFSET" "$BLOB_LEN" "$BLOB"

		dd if="$BLOB" of="$TMP_DIR/boot.img" bs=1 seek=$((KERNEL_OFF + OFFSET)) \
			conv=notrunc 2>/dev/null

		REBUILD_ID

		if [ "$WRITE" -eq 0 ]; then
			printf "\nDry run, nothing written. Repeat with -y to apply it.\n\n"
			exit 0
		fi

		dd if="$TMP_DIR/boot.img" of="$TARGET" bs=512 seek="$PART_START" \
			conv=notrunc,fsync 2>/dev/null
		sync
		printf "\nWritten\n\n"
		;;
	backup)
		if [ -z "${2:-}" ]; then USAGE; fi
		cp "$TMP_DIR/boot.img" "$2"
		printf "Boot partition saved to '%s'\n\n" "$2"
		;;
	restore)
		if [ -z "${2:-}" ]; then USAGE; fi
		[ -f "$2" ] || {
			printf "Error: '%s' not found\n" "$2" >&2
			exit 1
		}
		if [ "$WRITE" -eq 0 ]; then
			printf "Dry run, nothing written. Repeat with -y to apply it.\n\n"
			exit 0
		fi
		dd if="$2" of="$TARGET" bs=512 seek="$PART_START" conv=notrunc,fsync 2>/dev/null
		sync
		printf "Boot partition restored\n\n"
		;;
	*) USAGE ;;
esac
