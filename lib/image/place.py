#!/usr/bin/env python3
import concurrent.futures
import fcntl
import fnmatch
import hashlib
import json
import os
import re
import stat
import struct
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.realpath(__file__)), "../build"))
from cookbook import moves, side_file

MIB = 1 << 20
CHUNK = 4 * MIB
BLOCK = 4096
FRONT = 64 * MIB // BLOCK
EMPTY = bytes(BLOCK)
LARGE = 4 * MIB
LONGEST = 256 * MIB // BLOCK
SPARE = MIB
FICLONERANGE = 0x4020940D
FS_IOC_FIEMAP = 0xC020660B
FS_IOC_GETFLAGS = 0x80086601
FS_IOC_SETFLAGS = 0x40086602
FS_NOCOW_FL = 0x00800000
NODES = {"dev/console": (0o600, 5, 1), "dev/null": (0o666, 1, 3)}


class PlaceError(Exception):
    pass


def blocks_of(size):
    return -(-size // BLOCK)


def aligned(block):
    step = MIB // BLOCK
    return -(-block // step) * step


def free_blocks(filesystem):
    listing = subprocess.run(["dumpe2fs", filesystem], capture_output=True, text=True, env={**os.environ, "LC_ALL": "C"})
    if listing.returncode:
        raise PlaceError(f"{filesystem} cannot be read: {listing.stderr.strip()}")
    if not re.search(r"^Block size:\s+4096$", listing.stdout, re.M):
        raise PlaceError("the file system does not use 4096 byte blocks")
    found = []
    for line in re.findall(r"^  Free blocks: (.+)$", listing.stdout, re.M):
        for piece in line.split(", "):
            first, _, last = piece.partition("-")
            first, last = int(first), int(last or first) + 1
            if found and found[-1][1] == first:
                found[-1][1] = last
            else:
                found.append([first, last])
    if not found:
        raise PlaceError("the file system has no free space")
    return found


class Room:
    def __init__(self, free, start):
        self.free = free
        self.index = 0
        self.at = start
        self.skip()

    def skip(self):
        while self.index < len(self.free) and self.free[self.index][1] <= self.at:
            self.index += 1
        if self.index == len(self.free):
            raise PlaceError("the files do not fit")
        self.at = max(self.at, self.free[self.index][0])

    def take(self, runs):
        pieces = []
        for logical, count in runs:
            while count:
                self.skip()
                length = min(count, self.free[self.index][1] - self.at)
                pieces.append((logical, self.at, length))
                self.at += length
                logical += length
                count -= length
        return pieces


def regular(top):
    waiting = [""]
    while waiting:
        folder = waiting.pop()
        with os.scandir(os.path.join(top, folder)) as entries:
            for entry in entries:
                name = f"{folder}/{entry.name}" if folder else entry.name
                if entry.is_dir(follow_symlinks=False):
                    waiting.append(name)
                elif entry.is_file(follow_symlinks=False):
                    info = entry.stat(follow_symlinks=False)
                    yield name, info.st_size, info.st_mtime_ns


def media(path):
    with open(path, encoding="utf-8") as handle:
        return ["opt/muos/share/media/" + line.split()[0] for line in handle if line.split("#")[0].strip()]


def filled(path, size):
    runs = []
    at = 0
    with open(path, "rb") as handle:
        while at < blocks_of(size):
            data = handle.read(CHUNK)
            if not data:
                raise PlaceError(f"{path} ended early")
            count = blocks_of(len(data))
            if len(data) % BLOCK == 0 and data.find(EMPTY) < 0:
                found = [(at, count)]
            else:
                found = [(at + block, 1) for block in range(count) if data[block * BLOCK:(block + 1) * BLOCK].strip(b"\0")]
            for start, length in found:
                if runs and runs[-1][0] + runs[-1][1] == start:
                    runs[-1][1] += length
                else:
                    runs.append([start, length])
            at += count
    return runs


def in_order(work, items, path):
    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        places = list(pool.map(lambda item: first_place(path(item)), items))
        order = sorted(range(len(items)), key=places.__getitem__)
        return dict(zip(order, pool.map(lambda index: work(items[index]), order)))


class Region:
    def __init__(self, slot, folder, files, free, start):
        self.slot = slot
        self.path = os.path.join(folder, slot)
        self.files = {}
        self.start = start
        room = Room(free, start)
        names = sorted(files)
        value = hashlib.sha256()
        for name in names:
            source, size, mtime = files[name]
            value.update(f"{size} {mtime} {name}\n".encode("utf-8", "surrogateescape"))
        for name, runs in zip(names, self.runs([files[name] for name in names], value.hexdigest())):
            source, size, mtime = files[name]
            self.files[name] = (size, mtime, room.take(runs), source)
        value.update(repr((free, start)).encode())
        self.end = aligned(room.at)
        self.key = value.hexdigest()

    def runs(self, files, key):
        with open(self.path + ".lock", "w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            try:
                with open(self.path + ".runs", encoding="utf-8") as handle:
                    found = json.load(handle)
                if found["key"] == key:
                    return found["runs"]
            except (OSError, ValueError, KeyError):
                pass
            done = in_order(lambda item: filled(item[0], item[1]), files, lambda item: item[0])
            runs = [done[index] for index in range(len(files))]
            with open(self.path + ".new", "w", encoding="utf-8") as handle:
                json.dump({"key": key, "runs": runs}, handle)
            os.replace(self.path + ".new", self.path + ".runs")
            return runs

    def holds(self, name, size, mtime):
        found = self.files.get(name)
        return found[2] if found and found[:2] == (size, mtime) else None

    def ready(self, length):
        with open(self.path + ".lock", "w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            try:
                with open(self.path + ".key", encoding="utf-8") as handle:
                    if handle.read() == self.key and os.path.getsize(self.path + ".data") == length:
                        os.utime(self.path + ".data")
                        return self.path + ".data"
            except OSError:
                pass
            temporary = self.path + ".new"
            for old in (temporary, self.path + ".key"):
                if os.path.exists(old):
                    os.unlink(old)
            with open(temporary, "wb") as output:
                in_place(output)
                output.truncate(length)
                write_files(output, [(source, size, pieces) for size, _, pieces, source in self.files.values()])
                os.fsync(output.fileno())
            os.replace(temporary, self.path + ".data")
            with open(self.path + ".key", "w", encoding="utf-8") as handle:
                handle.write(self.key)
            return self.path + ".data"


def in_place(output):
    try:
        flags = struct.unpack("i", fcntl.ioctl(output.fileno(), FS_IOC_GETFLAGS, bytes(4)))[0]
        fcntl.ioctl(output.fileno(), FS_IOC_SETFLAGS, struct.pack("i", flags | FS_NOCOW_FL))
    except OSError:
        pass


def first_place(path):
    request = bytearray(struct.pack("<QQIIII", 0, 1 << 62, 0, 0, 1, 0) + bytes(56))
    try:
        with open(path, "rb") as handle:
            fcntl.ioctl(handle.fileno(), FS_IOC_FIEMAP, request)
    except OSError:
        return 0
    return struct.unpack_from("<Q", request, 40)[0]


def write_files(output, files):
    def write(item):
        source, size, pieces = item
        with open(source, "rb") as handle:
            if os.fstat(handle.fileno()).st_size != size:
                raise PlaceError(f"{source} changed while it was being read")
            for logical, start, length in pieces:
                at = start * BLOCK
                handle.seek(logical * BLOCK)
                left = min(size - logical * BLOCK, length * BLOCK)
                while left:
                    data = handle.read(min(CHUNK, left))
                    if not data:
                        raise PlaceError(f"{source} ended early")
                    os.pwrite(output.fileno(), data, at)
                    at += len(data)
                    left -= len(data)

    in_order(write, files, lambda item: item[0])


def clone(source, output, start, length):
    fcntl.ioctl(output.fileno(), FICLONERANGE, struct.pack("<qQQQ", source.fileno(), start * BLOCK, length * BLOCK, start * BLOCK))


def can_clone(store, filesystem):
    with tempfile.TemporaryFile(dir=store) as source, tempfile.TemporaryFile(dir=os.path.dirname(filesystem)) as output:
        in_place(source)
        in_place(output)
        source.write(bytes(BLOCK))
        source.flush()
        try:
            clone(source, output, 0, 1)
        except OSError:
            return False
    return True


def tidy(store, days):
    oldest = time.time() - days * 86400
    for entry in os.scandir(store):
        try:
            if not entry.name.endswith(".data") or entry.stat().st_mtime >= oldest:
                continue
        except FileNotFoundError:
            continue
        for path in (entry.path, entry.path[:-5] + ".key", entry.path[:-5] + ".runs"):
            try:
                os.unlink(path)
            except FileNotFoundError:
                pass


def clone_or_copy(source, output, start, length):
    try:
        clone(source, output, start, length)
    except OSError:
        at = start * BLOCK
        left = length * BLOCK
        while left:
            data = os.pread(source.fileno(), min(CHUNK, left), at)
            if not data:
                raise PlaceError("a shared area ended early") from None
            if data.strip(b"\0"):
                os.pwrite(output.fileno(), data, at)
            at += len(data)
            left -= len(data)


def cuts(free, points):
    marks = set(points)
    for start, end in free:
        marks.update((start, end))
    marks = sorted(mark for mark in marks if mark <= max(points))
    found = []
    for start, end in zip(marks, marks[1:]):
        parts = -(-(end - start) // LONGEST)
        step = aligned(-(-(end - start) // parts))
        found += [(at, min(end, at + step)) for at in range(start, end, step)]
    return found


def pruned(name, patterns):
    parts = name.split("/")
    return any(len(pattern) <= len(parts) and all(
        fnmatch.fnmatchcase(part, piece) and (part[0] != "." or piece[0] == ".") for part, piece in zip(parts, pattern)) for pattern in patterns)


def gather(packages, out, skip, dropped):
    files = {}
    for package in packages:
        for kind in ("runtime", "pkg"):
            source = os.path.join(out, kind, package)
            if os.path.isdir(source):
                for name, size, mtime in regular(source):
                    files[name] = (os.path.join(source, name), size, mtime)
                break
    return {name: value for name, value in files.items()
            if not any(fnmatch.fnmatchcase(name, pattern) for pattern in skip) and not pruned(name, dropped)}


def build(tree, filesystem, marks, store, arch, platform, cookbook, out, system, backgrounds, packages):
    length = os.path.getsize(filesystem)
    free = free_blocks(filesystem)
    front = aligned(free[0][0] + FRONT)
    skip = media(backgrounds)
    dropped = [pattern.rstrip("/").split("/") for pattern in side_file(cookbook, "prune") + [source for source, _ in moves(cookbook)]]
    os.makedirs(store, exist_ok=True)
    shared = Region(f"{arch}-{cookbook}", store, gather(packages, out, skip, dropped), free, front)
    owned = {name: (os.path.join(system, name), size, mtime) for name, size, mtime in regular(system)
             if shared.holds(name, size, mtime) is None and not any(fnmatch.fnmatchcase(name, pattern) for pattern in skip)}
    regions = [shared, Region(f"{platform}-{cookbook}", store, owned, free, shared.end)]

    plan = []
    first_names = {}
    own = []
    used = [set() for _ in regions]
    info = os.lstat(tree)
    plan += [b"R", b"/", info.st_mode & 0o7777, int(info.st_mtime)]
    count = 0

    def walk(folder, number):
        nonlocal count
        entries = sorted(os.scandir(os.path.join(tree, folder)), key=lambda entry: os.fsencode(entry.name))
        for entry in entries:
            name = f"{folder}/{entry.name}" if folder else entry.name
            if name == "lost+found":
                continue
            info = entry.stat(follow_symlinks=False)
            kind = stat.S_IFMT(info.st_mode)
            head = [os.fsencode(entry.name), number]
            details = [info.st_mode & 0o7777, int(info.st_mtime)]
            if kind == stat.S_IFDIR:
                count += 1
                mine = count
                plan.extend([b"D", *head, *details])
                walk(name, mine)
                for path, (mode, major, minor) in NODES.items():
                    if os.path.dirname(path) == name:
                        plan.extend([b"N", os.fsencode(os.path.basename(path)), mine, mode, int(info.st_mtime), major, minor])
            elif kind == stat.S_IFLNK:
                plan.extend([b"L", *head, *details, os.fsencode(os.readlink(entry.path))])
            elif kind == stat.S_IFREG:
                if info.st_nlink > 1 and (info.st_dev, info.st_ino) in first_names:
                    plan.extend([b"H", *head, first_names[info.st_dev, info.st_ino]])
                    continue
                first_names[info.st_dev, info.st_ino] = len(sizes)
                sizes.append(info.st_size)
                pieces = None
                for region, held in zip(regions, used):
                    pieces = region.holds(name, info.st_size, info.st_mtime_ns)
                    if pieces is not None:
                        held.add(name)
                        break
                plan.extend([b"F", *head, *details, info.st_size])
                if pieces is None:
                    own.append((name, info.st_size, len(plan)))
                    pieces = []
                plan.append(pieces)
            else:
                raise PlaceError(f"{name} is not a file, folder or link")

    sizes = []
    walk("", 0)

    room = Room(free, regions[-1].end)
    points = [0, front, *(region.end for region in regions)]
    written = []
    for name, size, at in sorted(own, key=lambda item: (item[1] < LARGE, item[0])):
        if size >= LARGE:
            room.at = aligned(room.at)
        plan[at] = room.take(filled(os.path.join(tree, name), size))
        written.append((os.path.join(tree, name), size, plan[at]))
        if size >= LARGE:
            points.append(aligned(room.at))
    points += [aligned(room.at), length // BLOCK]
    spans = cuts(free, points)

    text = bytearray()
    for item in plan:
        if isinstance(item, list):
            text += b"%d\0" % len(item) + b"".join(b"%d\0%d\0%d\0" % piece for piece in item)
        else:
            text += (item if isinstance(item, bytes) else b"%d" % item) + b"\0"
    subprocess.run(["ext4fill", filesystem, str(front)], input=bytes(text), check=True)

    tidy(store, int(os.environ.get("ROUX_BLOCK_DAYS") or 14))
    share = can_clone(store, filesystem)
    with open(filesystem, "r+b") as output:
        for region, held in zip(regions, used):
            if not share:
                write_files(output, [(source, size, pieces) for name, (size, _, pieces, source) in region.files.items() if name in held])
                continue
            absent = [(start, count) for name, (_, _, pieces, _) in region.files.items() if name not in held for _, start, count in pieces]
            with open(region.ready(length), "rb") as source:
                for start, end in spans:
                    if start < region.start or end > region.end:
                        continue
                    gaps = sorted((max(start, first), min(end, first + count)) for first, count in absent if first < end and first + count > start)
                    if sum(last - first for first, last in gaps) * BLOCK < SPARE:
                        gaps = []
                    for first, last in [*gaps, (end, end)]:
                        for left, right in free:
                            left, right = max(left, start), min(right, first)
                            if left < right:
                                clone_or_copy(source, output, left, right - left)
                        start = last
        write_files(output, written)
        os.fsync(output.fileno())
    with open(marks, "w", encoding="utf-8") as handle:
        handle.writelines(f"{start * BLOCK}\n" for start, _ in spans)
        handle.write(f"{length}\n")
    print("\t- Placed {} files: {} MiB shared by {}, {} MiB by {}, {} MiB of its own".format(
        len(sizes), sum(shared.files[name][0] for name in used[0]) // MIB, arch,
        sum(regions[1].files[name][0] for name in used[1]) // MIB, platform, sum(size for _, size, _ in own) // MIB))


if __name__ == "__main__":
    if len(sys.argv) < 12:
        sys.exit("Usage: place.py TREE FILESYSTEM MARKS STORE ARCH PLATFORM COOKBOOK ARCH_OUTPUT SYSTEM BACKGROUNDS PACKAGE...")
    try:
        build(*sys.argv[1:11], sys.argv[11:])
    except (OSError, PlaceError, subprocess.CalledProcessError) as error:
        sys.exit(f"Error: {error}")
