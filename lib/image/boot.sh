#!/bin/sh

ROUX_BOOT_ROOT=$ROUX_ROOT/device

ROUX_BOOT_FIELD() {
	python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1])).get(sys.argv[2], ""))' "$ROUX_BOOT_ROOT/$1/boot/boot.json" "$2"
}

ROUX_BOOT_LIST_FIELD() {
	python3 -I -c 'import json, sys; print(" ".join(json.load(open(sys.argv[1])).get(sys.argv[2], [])))' "$ROUX_BOOT_ROOT/$1/boot/boot.json" "$2"
}

ROUX_BOOT_DEVICES() {
	for ROUX_BD in "$ROUX_BOOT_ROOT"/*/boot/boot.json; do
		[ -f "$ROUX_BD" ] || continue
		ROUX_BD=${ROUX_BD%/boot/boot.json}
		printf '%s\n' "${ROUX_BD##*/}"
	done
}

ROUX_BOOT_LIST() {
	python3 -I -c '
import glob, json, os, sys
print("DEVICE\tCHIP\tKIND\tBUILDS")
for path in sorted(glob.glob(os.path.join(sys.argv[1], "*", "boot", "boot.json"))):
    with open(path, encoding="utf-8") as handle:
        boot = json.load(handle)
    kind = boot.get("kind", "")
    what = "kernel %s, device tree, bootloader" % boot["kernel"] if boot.get("kernel") else "device tree, boot package, boot image"
    print("\t".join((os.path.basename(os.path.dirname(os.path.dirname(path))), boot.get("chip", ""), kind, what)))
' "$ROUX_BOOT_ROOT" | ROUX_INFO table
}

ROUX_BOOT_CHECK() {
	[ -f "$ROUX_BOOT_ROOT/$1/boot/boot.json" ] || ROUX_DIE "No boot sources for $1 in device/ (see ./roux boot list)"
}

ROUX_BOOT_UNXZ() {
	for ROUX_BU in "$1"/*.xz; do
		[ -f "$ROUX_BU" ] || continue
		ROUX_BU_NAME=${ROUX_BU##*/}
		xz -dc "$ROUX_BU" >"$2/${ROUX_BU_NAME%.xz}"
	done
}

ROUX_BOOT_ALLWINNER() {
	ROUX_BA_SRC=$ROUX_BOOT_ROOT/$1/boot
	ROUX_BA_WORK=$2/work
	mkdir -p "$ROUX_BA_WORK"
	ROUX_BOOT_UNXZ "$ROUX_BA_SRC" "$ROUX_BA_WORK"
	cp "$ROUX_BA_SRC/boot_package.cfg" "$ROUX_BA_SRC/bootimg.json" "$ROUX_BA_WORK/"
	ROUX_LOG "Compiling the $1 device tree"
	dtc -q -I dts -O dtb -o "$ROUX_BA_WORK/dtb.bin" "$ROUX_BA_SRC/device.dts" || ROUX_DIE "The $1 device tree did not compile"
	ROUX_LOG "Packing the boot package"
	(cd "$ROUX_BA_WORK" && "$ROUX_ROOT/lib/tools/boot/dragonsecboot" -pack boot_package.cfg) >"$ROUX_BA_WORK/dragonsecboot.log" 2>&1 ||
		{ cat "$ROUX_BA_WORK/dragonsecboot.log" >&2; ROUX_DIE "dragonsecboot could not pack the $1 boot package"; }
	[ -s "$ROUX_BA_WORK/boot_package.fex" ] || ROUX_DIE "dragonsecboot made no boot package for $1"
	ROUX_LOG "Packing the boot image"
	mkdir -p "$ROUX_BA_WORK/bootimg"
	cp "$ROUX_BA_WORK/bootimg.json" "$ROUX_BA_WORK/bootimg/bootimg.json"
	cp "$ROUX_BA_WORK/kernel" "$ROUX_BA_WORK/bootimg/kernel"
	cp "$ROUX_BA_SRC/ramdisk.gz" "$ROUX_BA_WORK/bootimg/ramdisk"
	python3 -I "$ROUX_ROOT/lib/image/bootimg.py" pack "$ROUX_BA_WORK/bootimg" "$2/boot.img" >/dev/null
	cp "$ROUX_BA_WORK/boot_package.fex" "$ROUX_BA_WORK/dtb.bin" "$ROUX_BA_WORK/boot0.img" "$ROUX_BA_WORK/env.img" "$2/"
}

ROUX_BOOT_PKG() (
	ROUX_BOARD=$1
	ROUX_ARCH=$2
	ROUX_PLATFORM=
	ROUX_ARCH_GIVEN=
	ROUX_LOAD_CONFIG >/dev/null
	ROUX_BP_STAMP=$(ROUX_STAMP_OF "$3")
	printf '%s' "${ROUX_BP_STAMP%/stamp/*}/pkg/$3"
)

ROUX_BOOT_ROCKCHIP() {
	ROUX_BR_SRC=$ROUX_BOOT_ROOT/$1/boot
	ROUX_BR_KERNEL=$(ROUX_BOOT_FIELD "$1" kernel)
	ROUX_BR_DTB=$(ROUX_BOOT_FIELD "$1" dtb)
	ROUX_BR_MODULES=$(ROUX_BOOT_LIST_FIELD "$1" module_recipes)
	ROUX_LOG "Building the $ROUX_BR_KERNEL kernel${ROUX_BR_MODULES:+ and $ROUX_BR_MODULES}"
	"$ROUX_ROOT/roux" -a aarch64 build "$ROUX_BR_KERNEL" $ROUX_BR_MODULES || ROUX_DIE "The $ROUX_BR_KERNEL kernel did not build"
	ROUX_BR_PKG=$(ROUX_BOOT_PKG "" aarch64 "$ROUX_BR_KERNEL")
	mkdir -p "$2/boot" "$2/bootloader"
	ROUX_BOOT_UNXZ "$ROUX_BR_SRC" "$2/boot"
	for ROUX_BR_LOADER in $(ROUX_BOOT_LIST_FIELD "$1" loader); do
		mv "$2/boot/$ROUX_BR_LOADER" "$2/bootloader/"
	done
	for ROUX_BR_FILE in $(ROUX_BOOT_LIST_FIELD "$1" boot_files); do
		cp "$ROUX_BR_SRC/$ROUX_BR_FILE" "$2/boot/"
	done
	cp "$ROUX_BR_PKG/boot/Image" "$2/boot/Image"
	ROUX_BR_DEVICE=$ROUX_ROOT/device/$1/files/package/$ROUX_BR_DTB
	if [ -f "$ROUX_BR_DEVICE" ]; then
		cp "$ROUX_BR_DEVICE" "$2/boot/"
	elif [ -f "$ROUX_BR_PKG/boot/dtbs/$ROUX_BR_DTB" ]; then
		cp "$ROUX_BR_PKG/boot/dtbs/$ROUX_BR_DTB" "$2/boot/"
	fi
	[ -f "$2/boot/$ROUX_BR_DTB" ] || ROUX_DIE "Neither the kernel nor device/$1/boot has $ROUX_BR_DTB"
	ROUX_BOOT_MODULES "$1" "$2" "$ROUX_BR_PKG" "$ROUX_BR_MODULES"
}

ROUX_BOOT_MODULES() {
	rm -rf "${2:?}/lib"
	mkdir -p "$2/lib"
	cp -a "$3/lib/modules" "$2/lib/modules"
	ROUX_BM_RELEASE=$(ls "$2/lib/modules")
	mkdir -p "$2/lib/modules/$ROUX_BM_RELEASE/extra"
	[ ! -d "$ROUX_BOOT_ROOT/$1/boot/modules" ] || ROUX_BOOT_UNXZ "$ROUX_BOOT_ROOT/$1/boot/modules" "$2/lib/modules/$ROUX_BM_RELEASE/extra"
	for ROUX_BM_MOD in $4; do
		find "${3%/*}/$ROUX_BM_MOD/lib/modules" -name '*.ko' -exec cp {} "$2/lib/modules/$ROUX_BM_RELEASE/extra/" \;
	done
	if command -v depmod >/dev/null 2>&1 || [ -x /sbin/depmod ]; then
		PATH="$PATH:/sbin:/usr/sbin" depmod -b "$2" "$ROUX_BM_RELEASE" 2>/dev/null || ROUX_LOG "depmod could not index the modules; the device's own depmod can"
	fi
}

ROUX_BOOT_INGENIC() {
	ROUX_BI_KERNEL=$(ROUX_BOOT_FIELD "$1" kernel)
	ROUX_BI_FILE=$(ROUX_BOOT_FIELD "$1" kernel_file)
	ROUX_BI_DTB=$(ROUX_BOOT_FIELD "$1" dtb)
	ROUX_BI_ARGS=$(ROUX_BOOT_FIELD "$1" bootargs)
	ROUX_BI_PREFIX=$(ROUX_BOOT_FIELD "$1" kernel_prefix)
	ROUX_BI_MODULES=$(ROUX_BOOT_LIST_FIELD "$1" module_recipes)
	ROUX_LOG "Building the $ROUX_BI_KERNEL kernel${ROUX_BI_MODULES:+ and $ROUX_BI_MODULES}"
	"$ROUX_ROOT/roux" -b "$1" build "$ROUX_BI_KERNEL" $ROUX_BI_MODULES || ROUX_DIE "The $ROUX_BI_KERNEL kernel did not build"
	ROUX_BI_PKG=$(ROUX_BOOT_PKG "$1" "" "$ROUX_BI_KERNEL")
	[ -f "$ROUX_BI_PKG/boot/dtbs/$ROUX_BI_DTB" ] || ROUX_DIE "The $ROUX_BI_KERNEL kernel has no $ROUX_BI_DTB"
	mkdir -p "$2/boot" "$2/work"
	cp "$ROUX_BI_PKG/boot/dtbs/$ROUX_BI_DTB" "$2/work/board.dtb"
	if [ -n "$ROUX_BI_ARGS" ]; then
		fdtput -p -t s "$2/work/board.dtb" /chosen bootargs "$ROUX_BI_ARGS" || ROUX_DIE "Could not set the boot arguments in $ROUX_BI_DTB"
	fi
	ROUX_LOG "Appending $ROUX_BI_DTB to the kernel as $ROUX_BI_FILE"
	if [ -n "$ROUX_BI_PREFIX" ]; then
		[ -f "$ROUX_BI_PKG/boot/$ROUX_BI_PREFIX" ] || ROUX_DIE "The $ROUX_BI_KERNEL kernel has no $ROUX_BI_PREFIX"
		ROUX_LOG "Putting $ROUX_BI_PREFIX in front of the kernel"
	fi
	cat ${ROUX_BI_PREFIX:+"$ROUX_BI_PKG/boot/$ROUX_BI_PREFIX"} "$ROUX_BI_PKG/boot/vmlinuz.bin" "$2/work/board.dtb" >"$2/boot/$ROUX_BI_FILE"
	cp "$2/work/board.dtb" "$2/boot/$ROUX_BI_DTB"
	ROUX_BOOT_MODULES "$1" "$2" "$ROUX_BI_PKG" "$ROUX_BI_MODULES"
}

ROUX_BOOT_ACTIONS() {
	ROUX_BC_KERNEL=$(ROUX_BOOT_FIELD "$1" kernel)
	ROUX_BC_FILE=$(ROUX_BOOT_FIELD "$1" kernel_file)
	ROUX_BC_DTB=$(ROUX_BOOT_FIELD "$1" dtb)
	ROUX_BC_LOAD=$(ROUX_BOOT_FIELD "$1" load)
	ROUX_BC_ARGS=$(ROUX_BOOT_FIELD "$1" bootargs)
	ROUX_BC_MODULES=$(ROUX_BOOT_LIST_FIELD "$1" module_recipes)
	ROUX_LOG "Building the $ROUX_BC_KERNEL kernel${ROUX_BC_MODULES:+ and $ROUX_BC_MODULES}"
	"$ROUX_ROOT/roux" -b "$1" build "$ROUX_BC_KERNEL" $ROUX_BC_MODULES || ROUX_DIE "The $ROUX_BC_KERNEL kernel did not build"
	ROUX_BC_PKG=$(ROUX_BOOT_PKG "$1" "" "$ROUX_BC_KERNEL")
	[ -f "$ROUX_BC_PKG/boot/dtbs/$ROUX_BC_DTB" ] || ROUX_DIE "The $ROUX_BC_KERNEL kernel has no $ROUX_BC_DTB"
	mkdir -p "$2/boot"
	ROUX_LOG "Wrapping the kernel and ramdisk for U-Boot"
	python3 -I "$ROUX_ROOT/lib/image/uimage.py" kernel "$ROUX_BC_PKG/boot/zImage" "$2/boot/$ROUX_BC_FILE" --name "$ROUX_BC_KERNEL" --load "$ROUX_BC_LOAD" ||
		ROUX_DIE "Could not wrap the kernel"
	python3 -I "$ROUX_ROOT/lib/image/uimage.py" ramdisk "$ROUX_BC_PKG/boot/ramdisk.gz" "$2/boot/ramdisk.img" --name rootcheck ||
		ROUX_DIE "Could not wrap the ramdisk"
	cp "$ROUX_BC_PKG/boot/dtbs/$ROUX_BC_DTB" "$2/boot/kernel.dtb"
	printf 'uenvcmd=setenv os_type linux;\nbootargs=%s\n' "$ROUX_BC_ARGS" >"$2/boot/uEnv.txt"
	ROUX_BOOT_MODULES "$1" "$2" "$ROUX_BC_PKG" "$ROUX_BC_MODULES"
}

ROUX_BOOT_SUNXI() {
	ROUX_BS_KERNEL=$(ROUX_BOOT_FIELD "$1" kernel)
	ROUX_BS_FILE=$(ROUX_BOOT_FIELD "$1" kernel_file)
	ROUX_BS_RAMDISK=$(ROUX_BOOT_FIELD "$1" ramdisk_file)
	ROUX_BS_LIMIT=$(ROUX_BOOT_FIELD "$1" ramdisk_size)
	ROUX_BS_START=$(ROUX_BOOT_FIELD "$1" kernel_start)
	ROUX_BS_LOGO=$(ROUX_BOOT_FIELD "$1" ramdisk_logo)
	ROUX_LOG "Building the $ROUX_BS_KERNEL modules and ramdisk"
	"$ROUX_ROOT/roux" -b "$1" build "$ROUX_BS_KERNEL" || ROUX_DIE "The $ROUX_BS_KERNEL modules did not build"
	ROUX_BS_PKG=$(ROUX_BOOT_PKG "$1" "" "$ROUX_BS_KERNEL")
	mkdir -p "$2/boot"
	ROUX_BOOT_UNXZ "$ROUX_BOOT_ROOT/$1/boot" "$2/boot"
	[ -f "$2/boot/$ROUX_BS_FILE" ] || ROUX_DIE "device/$1/boot has no $ROUX_BS_FILE.xz"
	[ -z "$ROUX_BS_START" ] || python3 -I "$ROUX_ROOT/lib/image/uimage.py" start "$2/boot/$ROUX_BS_FILE" "$ROUX_BS_START" || ROUX_DIE "$ROUX_BS_FILE could not be changed"
	cp "$ROUX_BS_PKG/boot/ramdisk.gz" "$2/boot/$ROUX_BS_RAMDISK"
	[ -z "$ROUX_BS_LOGO" ] || python3 -I "$ROUX_ROOT/lib/image/logo.py" "$2/boot/$ROUX_BS_RAMDISK" "$ROUX_REPO_ROOT/internal/$ROUX_BS_LOGO" "$ROUX_BOOT_ROOT/$1/settings.json" || ROUX_DIE "The logo could not go into $ROUX_BS_RAMDISK"
	[ "$(wc -c <"$2/boot/$ROUX_BS_RAMDISK")" -le "$ROUX_BS_LIMIT" ] || ROUX_DIE "$ROUX_BS_RAMDISK is larger than the $ROUX_BS_LIMIT bytes that U-Boot hands over"
	truncate -s "$ROUX_BS_LIMIT" "$2/boot/$ROUX_BS_RAMDISK"
	ROUX_BOOT_MODULES "$1" "$2" "$ROUX_BS_PKG" ""
}

ROUX_BOOT_SIGMASTAR() {
	ROUX_BG_KERNEL=$(ROUX_BOOT_FIELD "$1" kernel)
	ROUX_BG_FILE=$(ROUX_BOOT_FIELD "$1" kernel_file)
	ROUX_LOG "Building the $ROUX_BG_KERNEL modules"
	"$ROUX_ROOT/roux" -b "$1" build "$ROUX_BG_KERNEL" || ROUX_DIE "The $ROUX_BG_KERNEL modules did not build"
	ROUX_BG_PKG=$(ROUX_BOOT_PKG "$1" "" "$ROUX_BG_KERNEL")
	mkdir -p "$2/boot"
	cp "$ROUX_BG_PKG/boot/$ROUX_BG_FILE" "$2/boot/$ROUX_BG_FILE"
	for ROUX_BG_MODULE in $(ROUX_BOOT_LIST_FIELD "$1" boot_modules); do
		find "$ROUX_BG_PKG/lib/modules" -name "$ROUX_BG_MODULE.ko" -exec cp {} "$2/boot/" \;
		[ -f "$2/boot/$ROUX_BG_MODULE.ko" ] || ROUX_DIE "The $ROUX_BG_KERNEL kernel has no $ROUX_BG_MODULE.ko"
	done
	ROUX_BOOT_MODULES "$1" "$2" "$ROUX_BG_PKG" ""
}

ROUX_BOOT_BUILD() {
	[ "$#" -gt 0 ] || ROUX_DIE "Name the devices, or all (see ./roux boot list)"
	[ "$#" -eq 1 ] && [ "$1" = all ] && set -- $(ROUX_BOOT_DEVICES)
	for ROUX_BB in "$@"; do ROUX_BOOT_CHECK "$ROUX_BB"; done
	ROUX_BUILD host-dtc
	for ROUX_BB in "$@"; do
		ROUX_BB_OUT=$ROUX_WORKSPACE/boot/$ROUX_BB
		ROUX_BB_START=$(date +%s)
		ROUX_LOG "Building $ROUX_BB-boot"
		rm -rf "$ROUX_BB_OUT"
		mkdir -p "$ROUX_BB_OUT"
		case "$(ROUX_BOOT_FIELD "$ROUX_BB" kind)" in
			allwinner) ROUX_BOOT_ALLWINNER "$ROUX_BB" "$ROUX_BB_OUT" ;;
			rockchip) ROUX_BOOT_ROCKCHIP "$ROUX_BB" "$ROUX_BB_OUT" ;;
			ingenic) ROUX_BOOT_INGENIC "$ROUX_BB" "$ROUX_BB_OUT" ;;
			actions) ROUX_BOOT_ACTIONS "$ROUX_BB" "$ROUX_BB_OUT" ;;
			sunxi) ROUX_BOOT_SUNXI "$ROUX_BB" "$ROUX_BB_OUT" ;;
			sigmastar) ROUX_BOOT_SIGMASTAR "$ROUX_BB" "$ROUX_BB_OUT" ;;
			*) ROUX_DIE "device/$ROUX_BB/boot/boot.json names no known kind" ;;
		esac
		rm -rf "$ROUX_BB_OUT/work"
		(cd "$ROUX_BB_OUT" && find . -type f ! -path './lib/*' | LC_ALL=C sort | xargs sha256sum) >"$ROUX_BB_OUT/SHA256SUMS"
		ROUX_LOG "Built $ROUX_BB-boot in $(($(date +%s) - ROUX_BB_START))s"
	done
	ROUX_OK "Boot parts are in $ROUX_WORKSPACE/boot"
}

ROUX_BOOT_UNPACK() {
	ROUX_BOOT_CHECK "$1"
	ROUX_BK_KIT=$ROUX_ROOT/device/$1/base
	[ -d "$ROUX_BK_KIT" ] || ROUX_DIE "$1 has no base kit to compare with"
	ROUX_BK_PART=$(ls "$ROUX_BK_KIT" | grep -E '^[0-9]+-boot\.img\.xz$' | head -n 1)
	[ -n "$ROUX_BK_PART" ] || ROUX_DIE "The $1 base kit has no boot partition"
	ROUX_BK_OUT=$ROUX_WORKSPACE/boot/$1/kit
	rm -rf "$ROUX_BK_OUT"
	mkdir -p "$ROUX_BK_OUT"
	xz -dc "$ROUX_BK_KIT/$ROUX_BK_PART" >"$ROUX_BK_OUT/boot.part"
	if head -c 8 "$ROUX_BK_OUT/boot.part" | grep -q ANDROID; then
		python3 -I "$ROUX_ROOT/lib/image/bootimg.py" unpack "$ROUX_BK_OUT/boot.part" "$ROUX_BK_OUT"
		rm -f "$ROUX_BK_OUT/boot.part"
	else
		mkdir -p "$ROUX_BK_OUT/files"
		mcopy -s -i "$ROUX_BK_OUT/boot.part" ::/ "$ROUX_BK_OUT/files/" || ROUX_DIE "The $1 boot partition is neither a boot image nor FAT"
		rm -f "$ROUX_BK_OUT/boot.part"
		ROUX_LOG "Copied the FAT boot partition's files"
	fi
	ROUX_OK "The $1 base kit's boot partition is unpacked in $ROUX_BK_OUT"
}

ROUX_BOOT_SHOW() {
	ROUX_BOOT_CHECK "$1"
	ROUX_BS_DIR=$ROUX_BOOT_ROOT/$1/boot
	printf 'Chip      %s (%s)\n' "$(ROUX_BOOT_FIELD "$1" chip)" "$(ROUX_BOOT_FIELD "$1" kind)"
	printf 'From      %s\n' "$(ROUX_BOOT_FIELD "$1" from)"
	if [ -n "$(ROUX_BOOT_FIELD "$1" kernel)" ]; then
		printf 'Kernel    %s, packages/recipes/kernel/%s.roux\n' "$(ROUX_BOOT_FIELD "$1" kernel)" "$(ROUX_BOOT_FIELD "$1" kernel)"
		[ -z "$(ROUX_BOOT_FIELD "$1" dtb)" ] || printf 'Tree      %s\n' "$(ROUX_BOOT_FIELD "$1" dtb)"
	else
		printf 'Kernel    vendor zImage, %s command line:\n' "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["name"])' "$ROUX_BS_DIR/bootimg.json")"
		printf '          %s\n' "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["cmdline"])' "$ROUX_BS_DIR/bootimg.json")"
		printf 'Edit      boot/%s/device.dts, boot_package.cfg, bootimg.json\n' "$1"
	fi
	printf 'Pieces    %s\n' "$(cd "$ROUX_BS_DIR" && ls | tr '\n' ' ')"
	if [ -f "$ROUX_WORKSPACE/boot/$1/SHA256SUMS" ]; then
		printf 'Built     %s, in workspace/boot/%s\n' "$(date -r "$ROUX_WORKSPACE/boot/$1/SHA256SUMS" '+%Y-%m-%d %H:%M')" "$1"
	else
		printf 'Built     not yet\n'
	fi
	[ ! -d "$ROUX_ROOT/device/$1/base" ] || printf 'Base kit  device/%s/base\n' "$1"
}

ROUX_BOOT() {
	ROUX_BOOT_SUB=${1:-}
	[ "$#" -eq 0 ] || shift
	case "$ROUX_BOOT_SUB" in
		list) ROUX_BOOT_LIST ;;
		build) ROUX_BOOT_BUILD "$@" ;;
		show) [ "$#" -eq 1 ] || USAGE; ROUX_BOOT_SHOW "$1" ;;
		unpack) [ "$#" -eq 1 ] || USAGE; ROUX_BOOT_UNPACK "$1" ;;
		*) USAGE ;;
	esac
}
