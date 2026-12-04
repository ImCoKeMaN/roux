import fnmatch
import os
import shutil
import subprocess
import sys
import tempfile

LEGACY_PACK = "usr/lib/muos-libpack.sqfs"
LIBRARY_DIRS = ("lib", "usr/lib")


def read_patterns(path):
    with open(path, encoding="utf-8") as handle:
        return [line.strip() for line in handle if line.strip() and not line.startswith("#")]


def resolve(root, path):
    current = path
    for _ in range(40):
        full = root + current
        if not os.path.islink(full):
            return current
        target = os.readlink(full)
        if target.startswith("/"):
            current = os.path.normpath(target)
        else:
            current = os.path.normpath(os.path.join(os.path.dirname(current), target))
    return None


def same_file(first, second):
    if os.path.getsize(first) != os.path.getsize(second):
        return False
    with open(first, "rb") as one, open(second, "rb") as two:
        while True:
            left = one.read(1 << 20)
            right = two.read(1 << 20)
            if left != right:
                return False
            if not left:
                return True


def main():
    if len(sys.argv) != 5:
        print("Usage: libpack.py IMAGE_ROOT PATTERN_LIST STORE_DIR PLATFORM", file=sys.stderr)
        return 2

    root = os.path.abspath(sys.argv[1]).rstrip("/")
    patterns = read_patterns(sys.argv[2])
    store = sys.argv[3]
    platform = sys.argv[4]
    output = os.path.join(store, platform + ".sqfs")

    legacy = os.path.join(root, LEGACY_PACK)
    if os.path.exists(legacy):
        os.remove(legacy)

    files = []
    for directory in LIBRARY_DIRS:
        base = os.path.join(root, directory)
        if not os.path.isdir(base) or os.path.islink(base):
            continue
        for name in sorted(os.listdir(base)):
            full = os.path.join(base, name)
            if os.path.islink(full) or not os.path.isfile(full):
                continue
            if name.endswith(".py"):
                continue
            if any(fnmatch.fnmatchcase(name, pattern) for pattern in patterns):
                files.append("/" + directory + "/" + name)

    if not files:
        for name in (platform + ".sqfs", platform + ".manifest"):
            if os.path.exists(os.path.join(store, name)):
                os.remove(os.path.join(store, name))
        print("\t  No libraries matched, library pack removed")
        return 0

    packed = set(files)
    aliases = []
    for directory in LIBRARY_DIRS:
        base = os.path.join(root, directory)
        if not os.path.isdir(base) or os.path.islink(base):
            continue
        for name in sorted(os.listdir(base)):
            alias = "/" + directory + "/" + name
            if not os.path.islink(root + alias):
                continue
            target = resolve(root, alias)
            if target in packed:
                aliases.append((alias, target))

    release_root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    stage = tempfile.mkdtemp(prefix=".libpack.", dir=release_root)
    try:
        manifest = []
        for path in files:
            source = root + path
            destination = stage + path
            os.makedirs(os.path.dirname(destination), exist_ok=True)
            shutil.copy2(source, destination)
            info = os.stat(source)
            manifest.append("F %d %d %s" % (info.st_size, int(info.st_mtime), path))
        for alias, target in aliases:
            manifest.append("L %s %s" % (alias, target))

        with open(os.path.join(stage, ".manifest"), "w", encoding="utf-8") as handle:
            handle.write("\n".join(manifest) + "\n")

        os.makedirs(store, exist_ok=True)
        temporary = os.path.join(stage, "pack.sqfs")
        subprocess.run(
            [
                "mksquashfs", stage, temporary, "-comp", "lz4", "-Xhc", "-b", "131072", "-noappend",
                "-no-xattrs", "-all-root", "-all-time", "0", "-mkfs-time", "0", "-reproducible", "-quiet",
                "-no-progress", "-e", "pack.sqfs",
            ],
            check=True,
            stdout=subprocess.DEVNULL,
        )

        changed = False
        for source, name in ((temporary, platform + ".sqfs"), (os.path.join(stage, ".manifest"), platform + ".manifest")):
            destination = os.path.join(store, name)
            if os.path.exists(destination) and same_file(source, destination):
                continue
            partial = "%s.%d.tmp" % (destination, os.getpid())
            shutil.copyfile(source, partial)
            os.chmod(partial, 0o644)
            os.replace(partial, destination)
            changed = True

        print("\t  Library pack %s (%d libraries, %d aliases, %d bytes)" % (
            "written" if changed else "unchanged", len(files), len(aliases), os.path.getsize(output)))
        return 0
    finally:
        shutil.rmtree(stage, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
