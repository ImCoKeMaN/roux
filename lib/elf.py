import os
import sys

# Prints the ELF files below a folder, NUL separated, leaving out kernel modules and firmware.
root = sys.argv[1]
out = sys.stdout.buffer
for folder, dirs, files in os.walk(root):
    if "/lib/firmware" in folder[len(root):] + "/":
        dirs[:] = []
        continue
    for name in files:
        path = os.path.join(folder, name)
        if name.endswith(".ko") or os.path.islink(path) or not os.path.isfile(path):
            continue
        try:
            with open(path, "rb") as handle:
                if handle.read(4) != b"\x7fELF":
                    continue
        except OSError:
            continue
        out.write(os.fsencode(path) + b"\0")
