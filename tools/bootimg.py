import hashlib
import json
import os
import struct
import sys

MAGIC = b"ANDROID!"
PARTS = ("kernel", "ramdisk", "second", "recovery_dtbo", "dtb")


def pages(size, page):
    return (size + page - 1) // page * page


def unpack(image_path, folder):
    with open(image_path, "rb") as handle:
        data = handle.read()
    start = data.find(MAGIC, 0, 4096)
    if start < 0:
        sys.exit(f"{image_path} is not an Android boot image")
    data = data[start:]
    (kernel_size, kernel_addr, ramdisk_size, ramdisk_addr, second_size, second_addr,
     tags_addr, page, version, os_version) = struct.unpack_from("<10I", data, 8)
    if version > 2:
        sys.exit(f"Boot image header version {version} is not supported")
    name = data[48:64].split(b"\0")[0].decode("ascii", "replace")
    cmdline = data[64:576].split(b"\0")[0].decode("ascii", "replace")
    image_id = data[576:608]
    extra = data[608:1632].split(b"\0")[0].decode("ascii", "replace")
    info = {
        "version": version, "page_size": page, "os_version": os_version, "name": name,
        "cmdline": cmdline, "extra_cmdline": extra,
        "kernel_addr": kernel_addr, "ramdisk_addr": ramdisk_addr, "second_addr": second_addr, "tags_addr": tags_addr,
        "id": image_id.hex(),
    }
    sizes = {"kernel": kernel_size, "ramdisk": ramdisk_size, "second": second_size, "recovery_dtbo": 0, "dtb": 0}
    if version >= 1:
        recovery_size, recovery_offset, header_size = struct.unpack_from("<IQI", data, 1632)
        sizes["recovery_dtbo"] = recovery_size
        info["header_size"] = header_size
        info["recovery_dtbo_offset"] = recovery_offset
    if version >= 2:
        dtb_size, dtb_addr = struct.unpack_from("<IQ", data, 1648)
        sizes["dtb"] = dtb_size
        info["dtb_addr"] = dtb_addr
    os.makedirs(folder, exist_ok=True)
    offset = page
    for part in PARTS:
        size = sizes[part]
        if size:
            with open(os.path.join(folder, part), "wb") as out:
                out.write(data[offset:offset + size])
        offset += pages(size, page)
    info["length"] = offset
    with open(os.path.join(folder, "bootimg.json"), "w", encoding="utf-8") as out:
        json.dump(info, out, indent=1)
        out.write("\n")
    print(f"Unpacked a version {version} boot image: " +
          ", ".join(f"{part} {sizes[part]} bytes" for part in PARTS if sizes[part]))


def read(folder, part):
    path = os.path.join(folder, part)
    if not os.path.exists(path):
        return b""
    with open(path, "rb") as handle:
        return handle.read()


def pack(folder, image_path, size=0):
    with open(os.path.join(folder, "bootimg.json"), encoding="utf-8") as handle:
        info = json.load(handle)
    version, page = info["version"], info["page_size"]
    blobs = {part: read(folder, part) for part in PARTS}
    if info.get("id") and int(info["id"], 16) == 0:
        image_id = bytes(32)
    else:
        digest = hashlib.sha1()
        for part in ("kernel", "ramdisk", "second") + (("recovery_dtbo",) if version >= 1 else ()) + (("dtb",) if version >= 2 else ()):
            digest.update(blobs[part])
            digest.update(struct.pack("<I", len(blobs[part])))
        image_id = digest.digest().ljust(32, b"\0")
    header = bytearray(MAGIC)
    header += struct.pack("<10I", len(blobs["kernel"]), info["kernel_addr"], len(blobs["ramdisk"]), info["ramdisk_addr"],
                          len(blobs["second"]), info["second_addr"], info["tags_addr"], page, version, info["os_version"])
    header += info["name"].encode("ascii").ljust(16, b"\0")
    header += info["cmdline"].encode("ascii").ljust(512, b"\0")
    header += image_id
    header += info["extra_cmdline"].encode("ascii").ljust(1024, b"\0")
    if version >= 1:
        recovery_offset = 0
        if blobs["recovery_dtbo"]:
            recovery_offset = page + sum(pages(len(blobs[part]), page) for part in ("kernel", "ramdisk", "second"))
        header += struct.pack("<IQI", len(blobs["recovery_dtbo"]), recovery_offset, info.get("header_size", 1660 if version >= 2 else 1648))
    if version >= 2:
        header += struct.pack("<IQ", len(blobs["dtb"]), info.get("dtb_addr", 0))
    image = bytes(header).ljust(page, b"\0")
    for part in PARTS:
        if blobs[part]:
            image += blobs[part].ljust(pages(len(blobs[part]), page), b"\0")
    if size:
        if len(image) > size:
            sys.exit(f"The boot image is {len(image)} bytes, more than the {size} byte partition")
        image = image.ljust(size, b"\0")
    with open(image_path, "wb") as out:
        out.write(image)
    print(f"Packed a version {version} boot image of {len(image)} bytes into {image_path}")


def from_parts(folder, out_folder):
    def value(name):
        with open(os.path.join(folder, f"boot.img-{name}"), encoding="ascii") as handle:
            return handle.read().strip()
    base = int(value("base"), 16)
    info = {
        "version": 0, "page_size": int(value("pagesize")), "os_version": 0, "name": value("board"),
        "cmdline": value("cmdline"), "extra_cmdline": "",
        "kernel_addr": (base + int(value("kerneloff"), 16)) & 0xFFFFFFFF,
        "ramdisk_addr": (base + int(value("ramdiskoff"), 16)) & 0xFFFFFFFF,
        "second_addr": (base + int(value("secondoff"), 16)) & 0xFFFFFFFF,
        "tags_addr": (base + int(value("tagsoff"), 16)) & 0xFFFFFFFF,
        "id": "",
    }
    os.makedirs(out_folder, exist_ok=True)
    with open(os.path.join(out_folder, "bootimg.json"), "w", encoding="utf-8") as out:
        json.dump(info, out, indent=1)
        out.write("\n")


def main():
    usage = "Usage: bootimg.py unpack IMAGE FOLDER | pack FOLDER IMAGE [SIZE] | parts FOLDER OUT"
    if len(sys.argv) < 4:
        sys.exit(usage)
    command = sys.argv[1]
    if command == "unpack":
        unpack(sys.argv[2], sys.argv[3])
    elif command == "pack":
        pack(sys.argv[2], sys.argv[3], int(sys.argv[4]) if len(sys.argv) > 4 else 0)
    elif command == "parts":
        from_parts(sys.argv[2], sys.argv[3])
    else:
        sys.exit(usage)


if __name__ == "__main__":
    main()
