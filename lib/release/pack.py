#!/usr/bin/env python3

import concurrent.futures
import fcntl
import hashlib
import os
import struct
import subprocess
import sys
import tempfile
import threading
import time
import zlib

MIB = 1 << 20
CHUNK = 4 * MIB
BLOCK = 192 * MIB
LONGEST = 256 * MIB
ENCODER = {9: 674, 8: 370, 7: 186, 6: 94, 5: 94, 4: 48, 3: 32, 2: 17, 1: 9}
HEADER_MAGIC = b"\xfd7zXZ\0"
FLAGS = b"\0\4"
FS_IOC_FIEMAP = 0xC020660B
FIEMAP_SYNC = 1
EXTENT_LAST = 0x1
PLAIN_EXTENT = EXTENT_LAST | 0x800 | 0x2000


class PackError(Exception):
    pass


def number(value):
    out = bytearray()
    while value >= 0x80:
        out.append(value & 0x7F | 0x80)
        value >>= 7
    out.append(value)
    return bytes(out)


def read_number(data, at):
    value = shift = 0
    while True:
        byte = data[at]
        value |= (byte & 0x7F) << shift
        at += 1
        if not byte & 0x80:
            return value, at
        shift += 7


def rounded(value):
    return (value + 3) & ~3


def one_block(path):
    size = os.path.getsize(path)
    with open(path, "rb") as handle:
        if handle.read(8) != HEADER_MAGIC + FLAGS:
            raise PackError(f"{path} does not start like an xz file")
        handle.seek(size - 12)
        footer = handle.read(12)
        if footer[10:] != b"YZ" or footer[8:10] != FLAGS:
            raise PackError(f"{path} does not end like an xz file")
        index_size = (struct.unpack("<I", footer[4:8])[0] + 1) * 4
        handle.seek(size - 12 - index_size)
        index = handle.read(index_size)
    if zlib.crc32(index[:-4]) != struct.unpack("<I", index[-4:])[0] or index[0]:
        raise PackError(f"{path} has a damaged index")
    count, at = read_number(index, 1)
    if count != 1:
        raise PackError(f"{path} holds {count} blocks instead of one")
    unpadded, at = read_number(index, at)
    plain, at = read_number(index, at)
    if 12 + rounded(unpadded) + index_size + 12 != size:
        raise PackError(f"{path} has the wrong size")
    return unpadded, plain


def ending(records):
    index = b"\0" + number(len(records)) + b"".join(number(unpadded) + number(plain) for unpadded, plain in records)
    index += bytes(rounded(len(index)) - len(index))
    index += struct.pack("<I", zlib.crc32(index))
    tail = struct.pack("<I", len(index) // 4 - 1) + FLAGS
    return index + struct.pack("<I", zlib.crc32(tail)) + tail + b"YZ"


def edges(image, marks):
    size = os.path.getsize(image)
    points = {0, size}
    try:
        with open(marks, encoding="ascii") as handle:
            points.update(int(line) for line in handle)
    except FileNotFoundError:
        pass
    points = sorted(point for point in points if 0 <= point <= size)
    spans = []
    for start, end in zip(points, points[1:]):
        step = BLOCK if end - start > LONGEST else end - start
        spans += [(at, min(end, at + step)) for at in range(start, end, step)]
    return spans


def placed(handle, start, end):
    found = []
    at = start
    while at < end:
        request = bytearray(struct.pack("<QQIIII", at, end - at, FIEMAP_SYNC, 0, 256, 0) + bytes(256 * 56))
        try:
            fcntl.ioctl(handle.fileno(), FS_IOC_FIEMAP, request)
        except OSError:
            return None
        mapped = struct.unpack_from("<I", request, 20)[0]
        if not mapped:
            break
        for item in range(mapped):
            logical, physical, length = struct.unpack_from("<QQQ", request, 32 + item * 56)
            flags, = struct.unpack_from("<I", request, 32 + item * 56 + 40)
            if flags & ~PLAIN_EXTENT:
                return None
            first, last = max(logical, start), min(logical + length, end)
            if first < last:
                found.append((first - start, physical + first - logical, last - first))
            at = logical + length
            if flags & EXTENT_LAST:
                at = end
    return found


def digest(image, start, end, places):
    key = None
    with open(image, "rb") as handle:
        where = placed(handle, start, end)
        if where is not None:
            key = hashlib.sha256(repr((os.fstat(handle.fileno()).st_dev, end - start, where)).encode()).hexdigest()
            try:
                with open(os.path.join(places, key)) as known:
                    return known.read()
            except OSError:
                pass
        value = hashlib.sha256()
        handle.seek(start)
        left = end - start
        while left:
            data = handle.read(min(CHUNK, left))
            if not data:
                raise PackError(f"{image} ended early")
            value.update(data)
            left -= len(data)
    if key:
        publish(os.path.join(places, key), value.hexdigest().encode())
    return value.hexdigest()


def publish(path, data):
    handle, temporary = tempfile.mkstemp(prefix=".new.", dir=os.path.dirname(path))
    with os.fdopen(handle, "wb") as output:
        output.write(data)
    os.replace(temporary, path)


def compress(image, start, end, level, path):
    command = ["xz", f"-{level}", "-T+1", f"--block-size={end - start}", "--check=crc64", "-c"]
    handle, temporary = tempfile.mkstemp(prefix=".new.", dir=os.path.dirname(path))
    try:
        with os.fdopen(handle, "wb") as output, open(image, "rb") as source:
            worker = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=output)
            running.add(worker)
            source.seek(start)
            left = end - start
            while left:
                data = source.read(min(CHUNK, left))
                if not data:
                    raise PackError(f"{image} ended early")
                worker.stdin.write(data)
                left -= len(data)
                progress.add(len(data))
            worker.stdin.close()
            if worker.wait():
                raise PackError("xz could not compress a block")
            running.discard(worker)
        if one_block(temporary)[1] != end - start:
            raise PackError("a compressed block has the wrong length")
        os.replace(temporary, path)
        temporary = None
    finally:
        if temporary:
            os.unlink(temporary)


class Progress:
    def __init__(self, shown):
        self.lock = threading.Lock()
        self.shown = shown
        self.total = self.done = self.told = 0

    def add(self, size):
        with self.lock:
            self.done += size
            if self.shown and time.monotonic() - self.told > 2:
                self.told = time.monotonic()
                print(f"\r{100 * self.done // max(self.total, 1)}%", end="", file=sys.stderr, flush=True)


def fitting(jobs, level, memory):
    with open("/proc/meminfo", encoding="ascii") as handle:
        total = next(int(line.split()[1]) // 1024 for line in handle if line.startswith("MemTotal:"))
    return max(1, min(jobs, total * memory // 100 // (ENCODER[level] + 2 * LONGEST // MIB)))


def tidy(folder, days):
    oldest = time.time() - days * 86400
    for entry in os.scandir(folder):
        try:
            if entry.is_file(follow_symlinks=False) and entry.stat(follow_symlinks=False).st_mtime < oldest:
                os.unlink(entry.path)
        except FileNotFoundError:
            pass


running = set()
progress = Progress(False)


def main():
    image, output, marks, store, level, jobs, memory, shown, days = sys.argv[1:]
    places = os.path.join(store, "places")
    os.makedirs(places, exist_ok=True)
    tidy(places, int(days))
    tidy(store, int(days))
    made = []

    def ready(span, patient=False):
        start, end = span
        name = f"{digest(image, start, end, places)}.{level}.xz"
        path = os.path.join(store, name)
        with open(os.path.join(store, name + ".lock"), "w") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | (0 if patient else fcntl.LOCK_NB))
            except BlockingIOError:
                return None
            if os.path.exists(path):
                os.utime(path)
                progress.add(end - start)
            else:
                compress(image, start, end, level, path)
                made.append(end - start)
        return path

    spans = edges(image, marks)
    progress.total = os.path.getsize(image)
    progress.shown = shown == "yes"
    records = []
    value = hashlib.sha256()
    with concurrent.futures.ThreadPoolExecutor(fitting(int(jobs), int(level), int(memory))) as pool, open(output, "wb") as result:
        def write(data):
            result.write(data)
            value.update(data)

        waiting = [pool.submit(ready, span) for span in spans]
        try:
            write(HEADER_MAGIC + FLAGS + struct.pack("<I", zlib.crc32(FLAGS)))
            for job, (start, end) in zip(waiting, spans):
                path = job.result() or ready((start, end), True)
                unpadded, plain = one_block(path)
                if plain != end - start:
                    raise PackError(f"{path} has the wrong length")
                records.append((unpadded, plain))
                with open(path, "rb") as block:
                    block.seek(12)
                    left = rounded(unpadded)
                    while left:
                        data = block.read(min(CHUNK, left))
                        if not data:
                            raise PackError(f"{path} ended early")
                        write(data)
                        left -= len(data)
            write(ending(records))
        except BaseException:
            for job in waiting:
                job.cancel()
            for worker in list(running):
                worker.kill()
            raise
    print(value.hexdigest())
    if progress.shown:
        print("\r100%", file=sys.stderr)
    print(f"{len(spans)} blocks, {len(spans) - len(made)} reused, {sum(made) // MIB} MiB compressed", file=sys.stderr)


if __name__ == "__main__":
    try:
        main()
    except (OSError, PackError) as error:
        sys.exit(f"Error: {error}")
