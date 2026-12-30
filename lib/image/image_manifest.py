import fcntl
import heapq
import json
import os
from pathlib import Path
import re
import shutil
import stat
import time
import sys
from contextlib import closing


def file_entries(directory, prefix=""):
    with os.scandir(directory) as entries:
        for entry in entries:
            info = entry.stat(follow_symlinks=False)
            name = prefix + "/" + entry.name
            if stat.S_ISDIR(info.st_mode):
                yield from file_entries(entry.path, name)
            else:
                value = [info.st_size]
                if entry.is_symlink():
                    value.append(os.readlink(entry.path))
                yield name, value


def package_entries(path):
    if Path(path).is_file():
        with open(path) as handle:
            for line in handle:
                yield line.rstrip("\n").split("\t", 1)


def snapshot(tree, packages, image, destination):
    with open(destination, "w") as handle:
        handle.write('{"format":1,"image":' + json.dumps(image))
        for group, entries in (("packages", package_entries(packages)), ("files", file_entries(tree))):
            handle.write(',"' + group + '":{')
            for index, (name, value) in enumerate(entries):
                if index:
                    handle.write(",")
                handle.write(json.dumps(name) + ":" + json.dumps(value))
            handle.write("}")
        handle.write("}\n")


class Reader:
    """Read one member at a time, including compact manifests from older builds."""

    def __init__(self, handle):
        self.handle = handle
        self.buffer = ""
        self.pos = 0
        self.decoder = json.JSONDecoder()

    def refill(self):
        chunk = self.handle.read(65536)
        self.buffer = self.buffer[self.pos:] + chunk
        self.pos = 0
        return bool(chunk)

    def peek(self):
        while True:
            while self.pos < len(self.buffer):
                c = self.buffer[self.pos]
                if not c.isspace():
                    return c
                self.pos += 1
            if not self.refill():
                return ""

    def expect(self, token):
        if self.peek() != token:
            raise ValueError(f"Expected {token!r} in Roux manifest")
        self.pos += 1

    def value(self):
        self.peek()
        while True:
            try:
                value, end = self.decoder.raw_decode(self.buffer, self.pos)
                self.pos = end
                return value
            except json.JSONDecodeError:
                # Valid entries consist of one filesystem path or a small metadata value.
                if len(self.buffer) - self.pos > 65536 or not self.refill():
                    raise ValueError("Invalid or oversized image manifest entry") from None

    def keys(self):
        self.expect("{")
        if self.peek() != "}":
            while True:
                key = self.value()
                if not isinstance(key, str):
                    raise ValueError("Expected a manifest key")
                self.expect(":")
                yield key
                if self.peek() == "}":
                    break
                self.expect(",")
        self.expect("}")


def load(db, path, side):
    metadata = {}
    with open(path) as handle:
        reader = Reader(handle)
        for key in reader.keys():
            if key in ("packages", "files"):
                for name in reader.keys():
                    value = reader.value()
                    size = value[0] if key == "files" else 0
                    db.execute(f"INSERT INTO entries(kind,name,{side},{side}_size) VALUES(?,?,?,?) "
                               f"ON CONFLICT(kind,name) DO UPDATE SET {side}=excluded.{side},{side}_size=excluded.{side}_size",
                               (key, json.dumps(name), json.dumps(value), size))
            elif key in ("format", "image"):
                metadata[key] = reader.value()
            else:
                raise ValueError(f"Unknown manifest field {key!r}")
        if reader.peek() or metadata.get("format") != 1:
            raise ValueError("Expected a Roux image manifest (format 1)")
    return metadata["image"]


def compare(old, new):
    import sqlite3
    with closing(sqlite3.connect("")) as db:
        db.execute("PRAGMA temp_store=FILE")
        db.execute("CREATE TABLE entries(kind,name,a,b,a_size,b_size,PRIMARY KEY(kind,name)) WITHOUT ROWID")
        print(f"{load(db, old, 'a')} -> {load(db, new, 'b')}")
        for key in ("packages", "files"):
            where = " FROM entries WHERE kind=? AND a IS NOT b"
            count, = db.execute("SELECT count(*)" + where, (key,)).fetchone()
            print(f"\n{count} {key} changed")
            query = "SELECT name,a,b,coalesce(b_size,0)-coalesce(a_size,0) AS delta" + where
            for name, a, b, delta in db.execute(query + " ORDER BY delta DESC,name", (key,)):
                name = json.loads(name)
                change = "+" if a is None else "-" if b is None else "~"
                if key == "files":
                    print(f"{change} {name}  {delta:+,} bytes")
                else:
                    print(f"{change} {name}  {json.loads(a) if a else '(absent)'} -> {json.loads(b) if b else '(absent)'}")


MANIFEST_NAME = re.compile(r"(.+)\.(\d{8}T\d{6}Z)\.(\d+)\.manifest\.json")


def manifests(directory):
    with os.scandir(directory) as entries:
        for entry in entries:
            match = MANIFEST_NAME.fullmatch(entry.name)
            if match and entry.is_file(follow_symlinks=False):
                yield entry.name, match


def setting(name, default):
    value = int(os.environ.get(name, default))
    if value < 1:
        raise ValueError(name + " must be a positive integer")
    return value


def publish(source, directory, image, images):
    keep = setting("ROUX_MANIFEST_KEEP", "20")
    days = setting("ROUX_MANIFEST_DAYS", "30")
    directory, images = Path(directory), Path(images)
    match = MANIFEST_NAME.fullmatch(Path(source).name)
    if not match or match.group(1) != image:
        raise ValueError("Unexpected image manifest name")
    directory.mkdir(parents=True, exist_ok=True)

    fd = os.open(directory, os.O_DIRECTORY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        shutil.move(source, directory / Path(source).name)
        for name, _ in list(manifests(images)):
            shutil.move(images / name, directory / name)

        cutoff = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime(time.time() - days * 86400))
        groups = {}
        for name, found in manifests(directory):
            groups.setdefault(found.group(1), []).append(((found.group(2), int(found.group(3))), name))
        places = [images.parent, *(place for place in images.parent.iterdir() if place.is_dir())]
        for owner, history in groups.items():
            retain = {name for _, name in heapq.nlargest(keep, history)}
            newest = max(history)[1]
            for (stamp, _), name in history:
                if name == newest and any((place / owner).is_file() for place in places):
                    continue
                if name not in retain or stamp < cutoff:
                    (directory / name).unlink(missing_ok=True)
    finally:
        os.close(fd)


if __name__ == "__main__":
    try:
        {"snapshot": snapshot, "compare": compare, "publish": publish}[sys.argv[1]](*sys.argv[2:])
    except (OSError, ValueError, KeyError, TypeError) as error:
        sys.exit(str(error))
    except Exception as error:
        if type(error).__module__ != "sqlite3":
            raise
        sys.exit(str(error))
