import fcntl
import os
import re
import struct
import sys
import threading

FS_IOC_FIEMAP = 0xC020660B
FIEMAP_EXTENT_LAST = 1
EXTENTS = 128
CHUNK = 1024 * 1024
READERS = 4
CACHED = re.compile(rb"local storage \((/[^)\n]+)\)")


def pieces(path):
    found, start, last = [], 0, False
    with open(path, "rb") as handle:
        while not last:
            buffer = bytearray(struct.pack("<QQIIII", start, 2 ** 63, 0, 0, EXTENTS, 0) + bytes(56 * EXTENTS))
            fcntl.ioctl(handle.fileno(), FS_IOC_FIEMAP, buffer)
            mapped = struct.unpack_from("<I", buffer, 20)[0]
            last = not mapped
            for index in range(mapped):
                logical, physical, length = struct.unpack_from("<QQQ", buffer, 32 + index * 56)
                last = bool(struct.unpack_from("<I", buffer, 72 + index * 56)[0] & FIEMAP_EXTENT_LAST)
                found.append((physical, path, logical, length))
                start = logical + length
    return found


def available():
    with open("/proc/meminfo", encoding="ascii") as handle:
        return next(int(line.split()[1]) * 1024 for line in handle if line.startswith("MemAvailable:"))


def read(turn, lock):
    buffer = memoryview(bytearray(CHUNK))
    while True:
        with lock:
            one = next(turn, None)
        if one is None:
            return
        _, path, at, length = one
        try:
            with open(path, "rb", buffering=0) as handle:
                end = at + length
                while at < end:
                    got = os.preadv(handle.fileno(), [buffer[:min(CHUNK, end - at)]], at)
                    if not got:
                        break
                    at += got
        except OSError:
            pass


def load(todo):
    if 4 * sum(one[3] for one in todo) > available():
        return
    turn, lock = iter(sorted(todo)), threading.Lock()
    threads = [threading.Thread(target=read, args=(turn, lock)) for _ in range(READERS)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()


def tree(top):
    todo = []
    for folder, _, names in os.walk(top):
        for name in names:
            path = os.path.join(folder, name)
            if os.path.isfile(path) and not os.path.islink(path):
                todo += pieces(path)
    load(todo)


def cached(listed, version, cache):
    with open(listed, encoding="utf-8") as handle:
        if handle.readline().rstrip("\n") != version:
            return
        names = handle.read().split("\n")
    todo = []
    for name in names:
        try:
            todo += pieces(os.path.join(cache, name))
        except OSError:
            pass
    load(todo)


def note(log, listed, version, cache):
    base = os.fsencode(cache) + b"/"
    found = set()
    with open(log, "rb") as handle:
        for line in handle:
            match = CACHED.search(line)
            if match and match[1].startswith(base):
                found.add(match[1][len(base):])
    if not found:
        return
    with open(listed + ".new", "wb") as handle:
        handle.write(version.encode() + b"\n" + b"\n".join(sorted(found)) + b"\n")
    os.replace(listed + ".new", listed)


def main():
    {"tree": tree, "cached": cached, "note": note}[sys.argv[1]](*sys.argv[2:])


try:
    main()
except (OSError, StopIteration):
    pass
