#!/usr/bin/env python3
"""Wraps a kernel or ramdisk in the header U-Boot's bootm expects, or moves where a wrapped kernel starts."""
import argparse
import struct
import sys
import zlib

HEADER = ">7I4B32s"
SIZE = struct.calcsize(HEADER)
MAGIC = 0x27051956
LINUX, ARM, UNCOMPRESSED = 5, 2, 0
KINDS = {"kernel": 2, "ramdisk": 3}


def seal(fields):
    fields[1] = 0
    fields[1] = zlib.crc32(struct.pack(HEADER, *fields))
    return struct.pack(HEADER, *fields)


def wrap(kind, source, target, name, load):
    with open(source, "rb") as handle:
        data = handle.read()
    if not data:
        sys.exit(f"{source} is empty")
    fields = [MAGIC, 0, 0, len(data), load, load, zlib.crc32(data),
              LINUX, ARM, KINDS[kind], UNCOMPRESSED, name.encode()[:32]]
    with open(target, "wb") as handle:
        handle.write(seal(fields))
        handle.write(data)


def start(path, address):
    with open(path, "r+b") as handle:
        raw = handle.read(SIZE)
        fields = list(struct.unpack(HEADER, raw)) if len(raw) == SIZE else [0]
        if fields[0] != MAGIC:
            sys.exit(f"{path} is not a U-Boot image")
        fields[4] = fields[5] = address
        handle.seek(0)
        handle.write(seal(fields))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_subparsers(dest="action", required=True)
    for kind in sorted(KINDS):
        action = actions.add_parser(kind)
        action.add_argument("source")
        action.add_argument("target")
        action.add_argument("--name", default="")
        action.add_argument("--load", type=lambda text: int(text, 0), default=0)
    action = actions.add_parser("start")
    action.add_argument("file")
    action.add_argument("address", type=lambda text: int(text, 0))
    args = parser.parse_args()
    if args.action == "start":
        start(args.file, args.address)
    else:
        wrap(args.action, args.source, args.target, args.name, args.load)


if __name__ == "__main__":
    main()
