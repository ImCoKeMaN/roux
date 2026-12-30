#!/usr/bin/env python3
"""Check the partition names in a finished image.

    names.py IMAGE

The boot partition must be labelled BOOT and the system partition ROOTFS. Start-up files on
a FAT partition that name the system partition must name the one in this image.
"""

import os
import re
import subprocess
import sys
import tempfile

import image

BOOT_LABEL = "BOOT"
ROOTFS_LABEL = "ROOTFS"
ROOT_OPTION = re.compile(rb"(?<!\w)root=(?:(PARTLABEL|LABEL)=([\w.-]+)|/dev/mmcblk\d+p(\d+))(?![\w$])")


def mtools(*command):
    result = subprocess.run(command, capture_output=True, env={**os.environ, "MTOOLS_SKIP_CHECK": "1"})
    if result.returncode:
        raise image.LayoutError(f"{command[0]} failed: {result.stderr.decode(errors='replace').strip()}")
    return result.stdout.decode(errors="replace")


def read(path, offset, size):
    with open(path, "rb") as handle:
        handle.seek(offset)
        return handle.read(size)


def is_fat(head):
    return head[510:512] == b"\x55\xaa" and (head[82:87] == b"FAT32" or head[54:59] in (b"FAT12", b"FAT16"))


def fat_label(path, offset):
    found = re.search(r"Volume label is (.+)", mtools("mlabel", "-s", "-i", f"{path}@@{offset}", "::"))
    return found.group(1).strip() if found else ""


def wrong_roots(path, offset, scheme, rootfs):
    problems = []
    with tempfile.TemporaryDirectory() as folder:
        mtools("mcopy", "-s", "-n", "-i", f"{path}@@{offset}", "::/*", folder)
        for parent, _, names in os.walk(folder):
            for name in sorted(names):
                with open(os.path.join(parent, name), "rb") as handle:
                    options = {match.groups() for match in ROOT_OPTION.finditer(handle.read())}
                for kind, value, number in sorted(options, key=str):
                    if number:
                        if int(number) != rootfs["number"]:
                            problems.append(f"{name} starts from partition {int(number)}, but the system is on partition {rootfs['number']}")
                        continue
                    wanted = value.decode()
                    actual = ROOTFS_LABEL if kind == b"LABEL" else rootfs["label"] if scheme == "gpt" else ""
                    if wanted != actual:
                        problems.append(f"{name} starts from a partition named {wanted}, but the system partition is named {actual or 'nothing'}")
    return problems


def check(path):
    table = image.read_gpt(path)
    rootfs = image.find(table, "rootfs")
    problems = []
    label = read(path, rootfs["offset"] + 1024 + 120, 16).split(b"\0")[0].decode(errors="replace")
    if label != ROOTFS_LABEL:
        problems.append(f"the system partition is labelled {label or 'nothing'}, not {ROOTFS_LABEL}")
    fats = [part for part in table["partitions"] if part["offset"] < rootfs["offset"] and is_fat(read(path, part["offset"], 512))]
    labels = [fat_label(path, part["offset"]) for part in fats]
    if labels.count(BOOT_LABEL) != 1:
        problems.append(f"one boot partition must be labelled {BOOT_LABEL}, found {', '.join(filter(None, labels)) or 'none'}")
    for part in fats:
        problems += wrong_roots(path, part["offset"], table["scheme"], rootfs)
    return problems


def main():
    if len(sys.argv) != 2:
        print("Usage: names.py IMAGE", file=sys.stderr)
        return 2
    try:
        problems = check(sys.argv[1])
    except (OSError, image.LayoutError) as error:
        problems = [str(error)]
    for problem in problems:
        print(f"{os.path.basename(sys.argv[1])}: {problem}", file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
