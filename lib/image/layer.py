import glob
import hashlib
import os
import shutil
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
TOOLS = ("mksquashfs", "depmod", "zip")


def listing(value, top):
    waiting = [top]
    while waiting:
        folder = waiting.pop()
        with os.scandir(folder) as entries:
            for entry in sorted(entries, key=lambda one: one.name):
                info = entry.stat(follow_symlinks=False)
                link = os.readlink(entry.path) if entry.is_symlink() else ""
                name = entry.path[len(top) + 1:]
                if entry.is_dir(follow_symlinks=False):
                    waiting.append(entry.path)
                    value.update(f"{info.st_mode:o} {name}\n".encode("utf-8", "surrogateescape"))
                else:
                    date = "" if link else info.st_mtime_ns
                    value.update(f"{info.st_mode:o} {info.st_size} {date} {name} {link}\n".encode("utf-8", "surrogateescape"))


def contents(value, path):
    value.update(f"{os.path.relpath(path, ROOT)}\n".encode())
    with open(path, "rb") as handle:
        value.update(hashlib.sha256(handle.read()).digest())


def dated(value, path):
    info = os.stat(path)
    value.update(f"{path} {info.st_size} {info.st_mtime_ns}\n".encode())


def user_data(system, built):
    with open(os.path.join(ROOT, "config/userdata.list"), encoding="utf-8") as handle:
        for line in handle:
            source, bar, _ = line.split("#", 1)[0].partition("|")
            if bar and not os.path.isdir(os.path.join(system, "opt/muos", source.strip())):
                yield from sorted(glob.glob(os.path.join(built, "*/platform/*/pkg/*/opt/muos", source.strip())))[:1]


def key(system, internal, built, platform, cookbook, lib32, *options):
    value = hashlib.sha256(repr((platform, cookbook, options)).encode())
    code = [path for kind in ("sh", "py") for path in glob.glob(os.path.join(ROOT, "lib/*/*." + kind))]
    code += glob.glob(os.path.join(ROOT, "config/*.list")) + glob.glob(os.path.join(ROOT, "device/platform", platform, "*.conf"))
    code += glob.glob(os.path.join(ROOT, "packages/cookbooks", cookbook + ".list"))
    for path in sorted(code):
        contents(value, path)
    value.update(open(os.path.join(internal, "share/conf/libpack.list"), "rb").read())
    for path in [shutil.which(name) for name in TOOLS] + [lib32]:
        if path:
            dated(value, path)
    for top in (system, os.path.join(internal, "init"), os.path.join(ROOT, "packages/cookbooks", cookbook), *user_data(system, built)):
        value.update(b"\n" + top.encode() + b"\n")
        if os.path.isdir(top):
            listing(value, top)
    return value.hexdigest()


def result(top, *options):
    value = hashlib.sha256(repr(options).encode())
    dated(value, shutil.which("mksquashfs"))
    listing(value, top)
    return value.hexdigest()


if __name__ == "__main__":
    print({"key": key, "result": result}[sys.argv[1]](*sys.argv[2:]))
