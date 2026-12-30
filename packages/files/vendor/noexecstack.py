import os
import struct
import sys

GNU_STACK = 0x6474E551
EXECUTE = 1


def clear(path):
    with open(path, "r+b") as handle:
        header = handle.read(64)
        if len(header) < 52 or header[:4] != b"\x7fELF" or header[5] != 1:
            return False
        wide = header[4] == 2
        table = struct.unpack_from("<Q" if wide else "<I", header, 32 if wide else 28)[0]
        size, count = struct.unpack_from("<HH", header, 54 if wide else 42)
        for index in range(count):
            entry = table + index * size
            handle.seek(entry)
            if struct.unpack("<I", handle.read(4))[0] != GNU_STACK:
                continue
            place = entry + (4 if wide else 24)
            handle.seek(place)
            flags = struct.unpack("<I", handle.read(4))[0]
            if not flags & EXECUTE:
                return False
            handle.seek(place)
            handle.write(struct.pack("<I", flags & ~EXECUTE))
            return True
    return False


def main():
    root = sys.argv[1]
    for folder, _, files in os.walk(root):
        for name in sorted(files):
            path = os.path.join(folder, name)
            if not os.path.islink(path) and os.path.isfile(path) and clear(path):
                print(f"Cleared the executable stack mark of {os.path.relpath(path, root)}")


if __name__ == "__main__":
    main()
