import struct
import sys
import zlib

HEADER = ">7I4B32s"
SIZE = struct.calcsize(HEADER)
MAGIC = 0x27051956


def start(path, address):
    with open(path, "r+b") as handle:
        raw = handle.read(SIZE)
        fields = list(struct.unpack(HEADER, raw)) if len(raw) == SIZE else [0]
        if fields[0] != MAGIC:
            sys.exit(f"{path} is not a U-Boot image")
        fields[1], fields[4], fields[5] = 0, address, address
        fields[1] = zlib.crc32(struct.pack(HEADER, *fields))
        handle.seek(0)
        handle.write(struct.pack(HEADER, *fields))


def main():
    if len(sys.argv) != 4 or sys.argv[1] != "start":
        sys.exit("Usage: uimage.py start FILE ADDRESS")
    start(sys.argv[2], int(sys.argv[3], 0))


if __name__ == "__main__":
    main()
