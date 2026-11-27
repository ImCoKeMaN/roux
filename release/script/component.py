#!/usr/bin/env python3
"""Locate an exact packaged component before the rootfs in a disk image."""

import mmap
import os
import sys


def MAIN() -> int:
    if len(sys.argv) != 4:
        print(f"usage: {sys.argv[0]} IMAGE COMPONENT LIMIT", file=sys.stderr)
        return 2

    IMAGE_PATH, COMPONENT_PATH, LIMIT_TEXT = sys.argv[1:]
    LIMIT = int(LIMIT_TEXT)

    with open(COMPONENT_PATH, "rb") as COMPONENT_FILE:
        COMPONENT = COMPONENT_FILE.read()
    if not COMPONENT:
        return 1

    with open(IMAGE_PATH, "rb") as IMAGE_FILE:
        MAP_LENGTH = min(LIMIT, os.fstat(IMAGE_FILE.fileno()).st_size)
        with mmap.mmap(IMAGE_FILE.fileno(), MAP_LENGTH, access=mmap.ACCESS_READ) as IMAGE_MAP:
            OFFSET = IMAGE_MAP.find(COMPONENT)

    if OFFSET < 0:
        return 1

    print(OFFSET)
    return 0


if __name__ == "__main__":
    raise SystemExit(MAIN())
