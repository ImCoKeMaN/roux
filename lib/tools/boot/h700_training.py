"""Let an H700 first loader reuse its saved memory training.

Usage: python3 -I lib/tools/boot/h700_training.py LOADER.img.xz [...]

LOADER is the loader.img.xz of a base kit. Only the first copy of the loader at
sector 16 is changed. The spare copy stays as the maker shipped it. The added
code is h700_training.s, linked at 0x21200.
"""

import hashlib
import lzma
import os
import struct
import subprocess
import sys

REGION_START = 2048
LOADER_START = 16 * 512
LOADER_SIZE = 65536
CODE_START = 0x1300
CODE_DIGEST = "3ef9463dd8bc4108ef7b145602b31356"
CHECKSUM_SEED = 0x5F0A6C39
CHECKSUM_AT = 12
ALLOW_AT = 0x94
NUMBER_AT = 0xB4
FREE_START = 0xAF0
HOOK_START = 0x1200
MARK_START = 0x12F8
MARK = b"MUTRAIN1"
CHOOSE = HOOK_START
START = HOOK_START + 0x40
CALLS = ((0x2292, 0x33C0, CHOOSE), (0xAE44, 0x77EC, START))
HOOK = bytes.fromhex(
    "10b500f03cf82449244acb6ddff890c0146824f00104644507d0002b0cdacc6f844206d1"
    "c2f800c006e00cf1010cc2f800c023f00043cb65bde8104002f0c0b838b50c4606f0d2fa"
    "98b9e36d002b15da124d13492a688a4210d10131296023f00043e36502f0acf800202146"
    "06f0befa20b1054600f003f8e067284638bd094b1868032253f8041f81eaf010013af9d1"
    "40f001007047000038000200340100072054554d00620003"
)


def CALL(place, target):
    offset = target - place - 4
    sign = int(offset < 0)
    first = (offset >> 23 & 1) ^ sign ^ 1
    second = (offset >> 22 & 1) ^ sign ^ 1
    high = 0xF000 | sign << 10 | offset >> 12 & 0x3FF
    low = 0xD000 | first << 13 | second << 11 | offset >> 1 & 0x7FF
    return struct.pack("<HH", high, low)


def WORD(data, place):
    return struct.unpack_from("<I", data, place)[0]


def CHECKSUM(data):
    total = sum(struct.unpack(f"<{len(data) // 4}I", data))
    return (total - WORD(data, CHECKSUM_AT) + CHECKSUM_SEED) & 0xFFFFFFFF


def PATCH(source):
    data = bytearray(source)
    if data[4:12] != b"eGON.BT0" or CHECKSUM(data) != WORD(data, CHECKSUM_AT):
        raise ValueError("no complete first loader at sector 16")
    if data[MARK_START:MARK_START + len(MARK)] == MARK:
        return None
    if hashlib.md5(data[CODE_START:]).hexdigest() != CODE_DIGEST:
        raise ValueError("this first loader is not the one the change was made for")
    if any(data[FREE_START:CODE_START]) or WORD(data, ALLOW_AT) >> 31 or WORD(data, NUMBER_AT):
        raise ValueError("the space for the change is already in use")
    for place, current, target in CALLS:
        if data[place:place + 4] != CALL(place, current):
            raise ValueError(f"unexpected code at {place:#x}")
        data[place:place + 4] = CALL(place, target)
    data[HOOK_START:HOOK_START + len(HOOK)] = HOOK
    data[MARK_START:MARK_START + len(MARK)] = MARK
    struct.pack_into("<I", data, CHECKSUM_AT, CHECKSUM(data))
    return bytes(data)


def UPDATE(path):
    with lzma.open(path) as packed:
        region = bytearray(packed.read())
    start = LOADER_START - REGION_START
    changed = PATCH(region[start:start + LOADER_SIZE])
    if changed is None:
        return "already changed"
    region[start:start + LOADER_SIZE] = changed
    part = path + ".part"
    with open(part, "wb") as target:
        subprocess.run(["xz", "-9e", "-T1", "-c"], input=bytes(region), stdout=target, check=True)
    os.chmod(part, os.stat(path).st_mode & 0o777)
    os.replace(part, path)
    return "changed"


def MAIN():
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    for path in sys.argv[1:]:
        try:
            print(f"{path}: {UPDATE(path)}")
        except (OSError, ValueError, lzma.LZMAError) as error:
            raise SystemExit(f"{path}: {error}")


if __name__ == "__main__":
    MAIN()
