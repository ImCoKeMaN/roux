import json
import os
import re
import struct
import subprocess
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import basekit

SECTOR = 512
ROOTFS_NAMES = ("rootfs", "system", "linux", "root", "os")
VENDOR_LIBRARIES = re.compile(
    r"^lib(mali|MALI|EGL|GLES|GLESv1_CM|GLESv2|gbm|IMG|srv_um|pvr|PVR|usc|glslcompiler|VK_IMG|rga|rockchip_mpp|"
    r"vpu|cedar|VE|MemAdapter|vdecoder|venc|ion|drm_mali|wayland-egl|OpenCL|vulkan_mali|trimui|tmenu)[^/]*\.so[0-9.]*$")
KEEP_ETC = ("init.d", "inittab", "modules", "modules-load.d", "modprobe.d", "asound.conf", "asound.state",
            "fstab", "profile", "os-release", "udev", "pulse", "pipewire", "wireplumber", "fw_env.config")


def kind(handle, offset):
    handle.seek(offset)
    head = handle.read(0x100000)
    if len(head) < 2048:
        return "unknown"
    if head[:8] == b"ANDROID!":
        return "android boot image"
    if head[:4] == b"hsqs":
        return "squashfs"
    if struct.unpack_from("<H", head, 1080)[0] == 0xEF53:
        return "ext4"
    if struct.unpack_from("<I", head, 1024)[0] == 0xE0F5E1E2:
        return "erofs"
    if head[510:512] == b"\x55\xaa" and (head[82:87] == b"FAT32" or head[54:59] in (b"FAT12", b"FAT16")):
        return "fat"
    if head[510:512] == b"\x55\xaa" and head[3:11] == b"EXFAT   ":
        return "exfat"
    if not head.strip(b"\0"):
        return "empty"
    stored = struct.unpack_from("<I", head, 0)[0]
    for size in (0x2000, 0x4000, 0x8000, 0x10000, 0x20000, 0x40000, 0x80000, 0x100000):
        if size <= len(head) and stored in (zlib.crc32(head[4:size]) & 0xFFFFFFFF, zlib.crc32(head[5:size]) & 0xFFFFFFFF):
            return "u-boot environment"
    return "raw"


BOOT_FILES = ("uEnv.txt", "boot.cmd", "boot.ini", "extlinux/extlinux.conf", "extlinux.conf", "cmdline.txt", "config.ini")


def mtools(source, offset, *command):
    result = subprocess.run([command[0], "-i", f"{source}@@{offset}"] + list(command[1:]), capture_output=True)
    return result.stdout if result.returncode == 0 else None


def boot_config(source, partitions):
    found = {}
    with open(source, "rb") as handle:
        for part in partitions:
            offset = part["first_lba"] * SECTOR
            if kind(handle, offset) != "fat":
                continue
            for name in BOOT_FILES:
                text = mtools(source, offset, "mtype", f"::/{name}")
                if text:
                    found[(part["number"], name)] = text.decode("utf-8", "replace")
    return found


def superblock(handle, offset):
    handle.seek(offset + 1024)
    block = handle.read(1024)
    if struct.unpack_from("<H", block, 56)[0] != 0xEF53:
        return None
    import uuid as uuidlib
    return str(uuidlib.UUID(bytes=block[104:120])), block[120:136].rstrip(b"\0").decode("utf-8", "replace")


def root_from_boot(source, table, partitions, configs):
    wanted = None
    for text in configs.values():
        match = re.search(r"\broot=(\S+)", text) or re.search(r"^rootuuid=(\S+)", text, re.M)
        if match:
            wanted = match.group(1) if "root=" in match.group(0) else f"UUID={match.group(1)}"
            if "${" not in wanted:
                break
        uuid = re.search(r"^rootuuid=(\S+)", text, re.M)
        if uuid:
            wanted = f"UUID={uuid.group(1)}"
    if not wanted:
        return None, None
    with open(source, "rb") as handle:
        for part in partitions:
            info = superblock(handle, part["first_lba"] * SECTOR)
            if wanted.startswith("UUID=") and info and info[0] == wanted[5:].lower():
                return part, wanted
            if wanted.startswith("LABEL=") and info and info[1] == wanted[6:]:
                return part, wanted
    device = re.search(r"p?(\d+)$", wanted)
    if wanted.startswith("/dev/") and device:
        for part in partitions:
            if part["number"] == int(device.group(1)):
                return part, wanted
    return None, wanted


def plan(source, rootfs_key):
    table, partitions = basekit.read_table(source)
    configs = boot_config(source, partitions)
    root_spec = None
    if rootfs_key:
        rootfs = basekit.by_key(partitions, rootfs_key)
    else:
        named = [part for part in partitions if part["label"].lower() in ROOTFS_NAMES]
        rootfs = named[0] if named else None
        if rootfs is None:
            rootfs, root_spec = root_from_boot(source, table, partitions, configs)
    rows = []
    with open(source, "rb") as handle:
        for part in partitions:
            rows.append((part["number"], part["label"], part["first_lba"] * SECTOR,
                         (part["last_lba"] - part["first_lba"] + 1) * SECTOR, kind(handle, part["first_lba"] * SECTOR)))
    if rootfs is None:
        linux = [row for row in rows if row[4] in ("ext4", "squashfs", "erofs")]
        if len(linux) == 1:
            rootfs = basekit.by_key(partitions, str(linux[0][0]))
    return rows, rootfs, partitions, configs, root_spec, table


def unpack_tree(image, fstype, tree):
    if fstype == "ext4":
        os.makedirs(tree, exist_ok=True)
        subprocess.run(["debugfs", "-R", f"rdump / {tree}", image], capture_output=True)
    elif fstype == "squashfs":
        subprocess.run(["unsquashfs", "-q", "-n", "-d", tree, image], capture_output=True)
    else:
        return False
    return True


def resolve(tree, path):
    current = tree
    for part in [part for part in path.split("/") if part]:
        candidate = os.path.join(current, part)
        for _ in range(8):
            if not os.path.islink(candidate):
                break
            target = os.readlink(candidate)
            candidate = os.path.join(tree, target.lstrip("/")) if target.startswith("/") else os.path.join(os.path.dirname(candidate), target)
        current = os.path.normpath(candidate)
    return current


def keep(tree, out):
    import shutil
    for wanted in ("lib/modules", "lib/firmware", "usr/lib/modules", "usr/lib/firmware"):
        real = resolve(tree, wanted)
        target = os.path.join(out, wanted)
        if os.path.isdir(real) and not os.path.exists(target):
            shutil.copytree(real, target, symlinks=True)
    etc = resolve(tree, "etc")
    if os.path.isdir(etc):
        for name in os.listdir(etc):
            if name in KEEP_ETC or name.startswith("rc"):
                source = os.path.join(etc, name)
                target = os.path.join(out, "etc", name)
                os.makedirs(os.path.dirname(target), exist_ok=True)
                if os.path.isdir(source) and not os.path.islink(source):
                    shutil.copytree(source, target, symlinks=True)
                else:
                    shutil.copy2(source, target, follow_symlinks=False)
    seen = set()
    for folder in ("lib", "usr/lib", "usr/lib/aarch64-linux-gnu", "vendor/lib", "usr/local/lib"):
        real = resolve(tree, folder)
        if not os.path.isdir(real) or real in seen:
            continue
        seen.add(real)
        for name in os.listdir(real):
            if VENDOR_LIBRARIES.match(name):
                os.makedirs(os.path.join(out, "vendor-lib"), exist_ok=True)
                shutil.copy2(os.path.join(real, name), os.path.join(out, "vendor-lib", name), follow_symlinks=False)
    for wanted in ("sbin/init", "bin/busybox", "bin/sh", "lib/libc.so.6", "usr/lib/libc.so.6"):
        real = resolve(tree, wanted)
        if os.path.isfile(real):
            os.makedirs(os.path.join(out, "probe"), exist_ok=True)
            shutil.copy2(real, os.path.join(out, "probe", wanted.replace("/", "_")))
    loads = {}
    pattern = re.compile(rb"\b(?:insmod|modprobe)\s+(?:-[a-zA-Z]+\s+)*([^\s;|&\"')]+)")
    for directory, folders, files in os.walk(tree):
        rel = os.path.relpath(directory, tree)
        if rel.startswith(("lib/modules", "usr/lib/modules", "lib/firmware", "usr/lib/firmware", "proc", "sys", "dev")):
            folders[:] = []
            continue
        for name in files:
            path = os.path.join(directory, name)
            try:
                if os.path.islink(path) or not os.path.isfile(path) or os.path.getsize(path) > 512 * 1024:
                    continue
                with open(path, "rb") as handle:
                    data = handle.read()
            except OSError:
                continue
            if b"\0" in data[:4096]:
                continue
            for match in pattern.finditer(data):
                module = os.path.basename(match.group(1).decode("utf-8", "replace")).replace(".ko", "")
                if re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]*", module):
                    loads.setdefault(module, set()).add("/" + os.path.relpath(path, tree))
    with open(os.path.join(out, "module-loads.json"), "w") as handle:
        json.dump({module: sorted(paths) for module, paths in sorted(loads.items())}, handle, indent=2)
    return loads


def file_text(path):
    try:
        with open(path, "rb") as handle:
            return handle.read(4 << 20).decode("utf-8", "replace")
    except OSError:
        return ""


def is_system(tree):
    return any(os.path.lexists(os.path.join(tree, path)) for path in ("sbin/init", "bin/sh", "usr/lib", "lib/ld-linux-aarch64.so.1"))


def embedded(source, partitions, before_lba, out):
    best = None
    with open(source, "rb") as handle:
        for part in partitions:
            offset = part["first_lba"] * SECTOR
            if part["first_lba"] >= before_lba or kind(handle, offset) != "fat":
                continue
            listing = mtools(source, offset, "mdir", "-/", "-b", "::/")
            for name in (listing or b"").decode("utf-8", "replace").splitlines():
                name = name.strip()
                if not name or name.endswith("/"):
                    continue
                target = os.path.join(out, "embedded.img")
                subprocess.run(["mcopy", "-o", "-n", "-i", f"{source}@@{offset}", name, target], capture_output=True)
                if os.path.exists(target):
                    with open(target, "rb") as image:
                        magic = image.read(4)
                    if magic == b"hsqs" and (best is None or os.path.getsize(target) > best[2]):
                        os.replace(target, os.path.join(out, "system.img"))
                        best = (part["number"], name, os.path.getsize(os.path.join(out, "system.img")), offset)
                    elif os.path.exists(target):
                        os.remove(target)
    return best


def report(out, fstype):
    lines = []
    modules_root = None
    for base in ("lib/modules", "usr/lib/modules"):
        if os.path.isdir(os.path.join(out, base)):
            modules_root = os.path.join(out, base)
            break
    kernels = sorted(os.listdir(modules_root)) if modules_root else []
    lines.append(f"Rootfs filesystem: {fstype}")
    lines.append(f"Kernel versions: {', '.join(kernels) or 'none found'}")
    for kernel in kernels:
        count = sum(1 for _, _, files in os.walk(os.path.join(modules_root, kernel)) for name in files if name.endswith((".ko", ".ko.xz", ".ko.gz", ".ko.zst")))
        lines.append(f"  {kernel}: {count} modules")
    loads = json.load(open(os.path.join(out, "module-loads.json"))) if os.path.exists(os.path.join(out, "module-loads.json")) else {}
    present = set()
    if modules_root:
        for _, _, files in os.walk(modules_root):
            present.update(name.split(".ko")[0].replace("-", "_") for name in files if ".ko" in name)
    lines.append(f"Modules the stock scripts load ({len(loads)}): {', '.join(loads) or 'none found'}")
    for module, paths in loads.items():
        missing = "" if module.replace("-", "_") in present else "  (not among this kernel's modules)"
        lines.append(f"  {module}: {', '.join(paths[:3])}{' and more' if len(paths) > 3 else ''}{missing}")
    vendor = sorted(os.listdir(os.path.join(out, "vendor-lib"))) if os.path.isdir(os.path.join(out, "vendor-lib")) else []
    gpu = "PowerVR" if any(name.startswith(("libIMG", "libsrv_um", "libpvr", "libPVR")) for name in vendor) else \
        "Mali" if any(name.lower().startswith("libmali") for name in vendor) else "unknown"
    lines.append(f"GPU: {gpu}")
    lines.append(f"Vendor libraries kept: {', '.join(vendor) or 'none'}")
    firmware = os.path.join(out, "lib", "firmware")
    if os.path.isdir(firmware):
        count = sum(len(files) for _, _, files in os.walk(firmware))
        lines.append(f"Firmware files kept: {count}")
    probe = os.path.join(out, "probe")
    if os.path.isdir(probe):
        for name in sorted(os.listdir(probe)):
            described = subprocess.run(["file", "-b", os.path.join(probe, name)], capture_output=True, text=True).stdout.strip()
            lines.append(f"{name.replace('_', '/')}: {described}")
    for name in ("asound.state", "asound.conf"):
        if os.path.exists(os.path.join(out, "etc", name)):
            controls = re.findall(r"name '([^']+)'", file_text(os.path.join(out, "etc", name)))
            lines.append(f"etc/{name}: {len(controls)} mixer controls" + (f", such as {', '.join(controls[:8])}" if controls else ""))
    release = file_text(os.path.join(out, "etc", "os-release"))
    if release:
        name = re.search(r'^PRETTY_NAME="?([^"\n]+)', release, re.M)
        lines.append(f"Stock system: {name.group(1) if name else 'unnamed'}")
    init = os.path.join(out, "etc", "init.d")
    if os.path.isdir(init):
        lines.append(f"Init scripts: {', '.join(sorted(os.listdir(init)))}")
    return lines


def main():
    arguments = sys.argv[1:]
    try:
        if arguments and arguments[0] == "plan" and len(arguments) in (2, 3):
            rows, rootfs, partitions, configs, root_spec, table = plan(arguments[1], arguments[2] if len(arguments) == 3 else None)
            for number, label, offset, size, found in rows:
                mark = "  <- rootfs" if rootfs and rootfs["number"] == number else ""
                print(f"# {number:>2} {label:<16} {offset // 1048576:>7} MiB {size // 1048576:>7} MiB  {found}{mark}", file=sys.stderr)
            if not rootfs:
                print("rip: no rootfs partition found; name it as the last argument (its number or label)", file=sys.stderr)
                return 1
            later = [part for part in partitions if part["first_lba"] > rootfs["first_lba"]]
            makes = 1 if later or (table["scheme"] == "mbr" and len(partitions) < 4) else 0
            print(rootfs["number"], rootfs["first_lba"] * SECTOR, (rootfs["last_lba"] - rootfs["first_lba"] + 1) * SECTOR, makes)
        elif arguments and arguments[0] == "embedded" and len(arguments) == 4:
            table, partitions = basekit.read_table(arguments[1])
            found = embedded(arguments[1], partitions, int(arguments[2]) // SECTOR, arguments[3])
            if not found:
                return 1
            print(found[0], found[3], found[1])
        elif arguments and arguments[0] == "boot" and len(arguments) == 3:
            source, out = arguments[1], arguments[2]
            table, partitions = basekit.read_table(source)
            configs = boot_config(source, partitions)
            os.makedirs(os.path.join(out, "boot"), exist_ok=True)
            lines = [f"Partition table: {table['scheme'].upper()}"]
            for (number, name), text in configs.items():
                with open(os.path.join(out, "boot", name.replace("/", "_")), "w") as handle:
                    handle.write(text)
                lines.append(f"Boot file on partition {number}: {name}")
            joined = "\n".join(configs.values())
            for key in ("kernelversion", "kernelimg", "fdtfile", "fdtfilehdmi", "console", "rootfstype", "overlays"):
                match = re.search(rf"^{key}=(.*)$", joined, re.M)
                if match:
                    lines.append(f"{key}: {match.group(1).strip()}")
            root, spec = root_from_boot(source, table, partitions, configs)
            with open(os.path.join(out, "root.json"), "w") as handle:
                json.dump({"spec": spec or ""}, handle)
            if spec:
                lines.append(f"The bootloader mounts the rootfs as {spec}" + (f", partition {root['number']} on this card" if root else ""))
                if spec.startswith("UUID="):
                    lines.append(f"  MustardOS's rootfs must be made with this UUID (mke2fs -U {spec[5:]}), or the boot files changed to match it")
                if spec.startswith("LABEL="):
                    lines.append(f"  MustardOS's rootfs must carry the label {spec[6:]}, or the boot files changed to match it")
            with open(source, "rb") as handle:
                for part in partitions:
                    if kind(handle, part["first_lba"] * SECTOR) == "fat":
                        listing = mtools(source, part["first_lba"] * SECTOR, "mdir", "-/", "-b", "::/")
                        if listing:
                            names = [line.strip() for line in listing.decode("utf-8", "replace").splitlines()]
                            kernels = [name for name in names if os.path.basename(name).lower() in ("image", "zimage", "uimage", "kernel.img", "image.gz", "boot.img")]
                            trees = [name for name in names if name.lower().endswith(".dtb")]
                            lines.append(f"Partition {part['number']} (FAT): kernels {', '.join(kernels) or 'none'}; {len(trees)} device trees" + (f", such as {', '.join(os.path.basename(t) for t in trees[:4])}" if trees else ""))
            with open(os.path.join(out, "boot.txt"), "w") as handle:
                handle.write("\n".join(lines) + "\n")
            print("\n".join(lines))
        elif arguments and arguments[0] == "analyse" and len(arguments) == 3:
            image, out = arguments[1], arguments[2]
            os.makedirs(out, exist_ok=True)
            with open(image, "rb") as handle:
                fstype = kind(handle, 0)
            tree = out + ".tree"
            if unpack_tree(image, fstype, tree):
                subprocess.run(["chmod", "-R", "u+rwX", tree], capture_output=True)
                if not is_system(tree):
                    subprocess.run(["rm", "-rf", tree])
                    with open(os.path.join(out, "not-a-system"), "w") as handle:
                        handle.write("no /sbin/init, /bin/sh or /usr/lib\n")
                    print("rip: that partition holds no system", file=sys.stderr)
                    return 3
                keep(tree, out)
                subprocess.run(["chmod", "-R", "u+w", tree], capture_output=True)
                subprocess.run(["rm", "-rf", tree])
            else:
                print(f"rip: the rootfs is {fstype}, which rip cannot read yet; the base image is still made", file=sys.stderr)
            lines = report(out, fstype)
            with open(os.path.join(out, "report.txt"), "w") as handle:
                handle.write("\n".join(lines) + "\n")
            print("\n".join(lines))
        else:
            print("rip.py plan SOURCE [ROOTFS] | boot SOURCE OUTPUT | analyse ROOTFS-IMAGE OUTPUT", file=sys.stderr)
            return 2
    except (basekit.KitError, OSError) as error:
        print(f"rip: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
