import re
import struct
import sys
import unicodedata
import zlib
from collections import defaultdict
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

MAGIC = b"MUXCHEAT"
VERSION = 1
REGIONS = {
    "Argentina", "Asia", "Australia", "Austria", "Belgium", "Brazil", "Canada", "China", "Denmark", "Europe",
    "Finland", "France", "Germany", "Greece", "Hong Kong", "Italy", "Japan", "Korea", "Latin America", "Mexico",
    "Netherlands", "New Zealand", "Norway", "Poland", "Portugal", "Russia", "Scandinavia", "Spain", "Sweden",
    "Taiwan", "UK", "United Kingdom", "USA", "World",
}
SHORT_REGIONS = {"U": "USA", "E": "Europe", "J": "Japan", "W": "World"}
METHODS = {
    "Action Replay", "Code Breaker", "Codebreaker", "Game Buster", "Game Genie", "Game Shark", "GameShark",
    "Pro Action Replay", "Rumbles", "Xploder",
}
ARTICLES = {"a", "an", "the"}
FIELD = re.compile(r"^\s*cheat(\d+)_(\w+)\s*=\s*(.*?)\s*$")
LANGUAGE = re.compile(r"^[A-Z][a-z](-[A-Za-z]+)?$")
PLACEHOLDER = re.compile(r"^[0-9A-Fa-fXx:+\- ]*XX[0-9A-Fa-fXx:+\- ]*$", re.I)
GENIE = re.compile(r"^[A-Z0-9]{4}-[A-Z0-9]{4}$")
MEMORY_FIELDS = (
    ("cheat_type", 0), ("memory_search_size", 3), ("big_endian", 0), ("address_bit_position", 255), ("address", 0),
    ("value", 0), ("repeat_count", 1), ("repeat_add_to_address", 0), ("repeat_add_to_value", 0),
)


def plain(text):
    text = unicodedata.normalize("NFKD", text)
    return "".join(c for c in text if not unicodedata.combining(c))


def title_key(name):
    title = re.split(r"[(\[]", name, maxsplit=1)[0]
    words = re.findall(r"[a-z0-9]+", plain(title if title.strip() else name).replace("&", " and ").lower())
    kept = [word for word in words if word not in ARTICLES]
    return "".join(kept or words)


def tags(name):
    found, depth, start = [], 0, 0
    for index, char in enumerate(name):
        if char in "([":
            if depth == 0:
                start = index + 1
            depth += 1
        elif char in ")]" and depth:
            depth -= 1
            if depth == 0:
                found.append(name[start:index].strip())
    return found


def sort_tags(name):
    regions, methods, extras = [], [], []
    for tag in tags(name):
        parts = [part.strip() for part in tag.split(",")]
        if all(part in REGIONS for part in parts):
            regions += parts
        elif tag in SHORT_REGIONS:
            regions.append(SHORT_REGIONS[tag])
        elif tag in METHODS:
            methods.append(tag)
        elif not all(LANGUAGE.match(part) for part in parts):
            extras.append(tag)
    return regions, methods, extras


def number(value, fallback):
    value = str(value).strip().lower()
    if value in ("true", "false"):
        return int(value == "true")
    try:
        return int(value, 0) & 0xFFFFFFFF
    except ValueError:
        return fallback


def memory_code(cheat):
    values = [number(cheat.get(name, default), default) for name, default in MEMORY_FIELDS]
    return "@" + ",".join(map(str, values)) if 1 <= values[0] <= 7 else ""


def usable(code):
    if "?" in code:
        return False
    return GENIE.match(code) is not None or not PLACEHOLDER.match(code.replace("0x", "").replace("0X", ""))


def clean(text):
    return " ".join(text.replace("\0", " ").split())


def read_cheats(path):
    cheats = defaultdict(dict)
    for line in path.read_bytes().decode("utf-8", "replace").splitlines():
        match = FIELD.match(line)
        if match:
            value = match[3]
            if len(value) >= 2 and value[0] == value[-1] == '"':
                value = value[1:-1]
            cheats[int(match[1])][match[2]] = value.strip()

    records, seen, codes, heading = [], set(), 0, None
    for _, cheat in sorted(cheats.items()):
        name = clean(cheat.get("desc", ""))
        if cheat.get("handler") == "1":
            code = memory_code(cheat)
        elif "code" in cheat:
            code = cheat["code"] if usable(cheat["code"]) else ""
        else:
            heading = name
            continue
        if not code or (name, code) in seen:
            continue
        if heading is not None:
            records.append("h" + heading)
            heading = None
        seen.add((name, code))
        records += ["n" + (name or code), "c" + code]
        codes += 1
    return records, codes


def read_file(path):
    records, codes = read_cheats(path)
    if not codes:
        return None
    regions, methods, extras = sort_tags(path.stem)
    label = ", ".join(regions + extras + methods) or clean(path.stem)
    head = ["f" + label, "r" + "\x1f".join(regions), "x" + "\x1f".join(extras)]
    return title_key(path.stem), (len(extras), path.stem), head + records, codes


def pack_entry(item):
    title, records = item
    raw = b"".join(record.encode() + b"\0" for record in ["t" + title] + records)
    return zlib.crc32(title.encode()), zlib.compress(raw, 9), len(raw)


def text_at(data, at):
    end = data.index(0, at)
    return data[at:end].decode("utf-8", "replace"), end + 1


def read_usrcheat(data):
    at, entries = 0x100, {}
    while True:
        game, checksum, offset, _ = struct.unpack_from("<4I", data, at)
        if not game:
            return entries
        at += 16
        _, here = text_at(data, offset)
        here = (here + 3) & ~3
        items = struct.unpack_from("<I", data, here)[0] & 0xFFFFFF
        here += 36
        records, codes, left, grouped = [], 0, 0, False
        for _ in range(items):
            flags = struct.unpack_from("<I", data, here)[0]
            name, here = text_at(data, here + 4)
            _, here = text_at(data, here)
            here = (here + 3) & ~3
            if flags & 0x10000000:
                records.append(("e" if flags & 0x01000000 else "h") + clean(name))
                left, grouped = flags & 0xFFFFFF, True
                continue
            count = struct.unpack_from("<I", data, here)[0]
            words = struct.unpack_from(f"<{count}I", data, here + 4)
            here += 4 + 4 * count
            if left == 0 and grouped:
                records.append("h")
                grouped = False
            if words:
                records += ["n" + clean(name), "c" + "+".join(f"{word:08X}" for word in words)]
                codes += 1
            left = max(0, left - 1)
        if codes:
            entries[f"#{game:08X}{checksum:08X}"] = records, codes


def code_set(records):
    return frozenset(record[1:] for record in records if record[0] == "c")


def main():
    source, listing, usrcheat, target = map(Path, sys.argv[1:5])
    systems = defaultdict(list)
    for line in listing.read_text().splitlines():
        folder, system = line.split("|")
        if not (source / folder).is_dir():
            sys.exit(f"The cheat collection has no folder called {folder}")
        systems[system].append(source / folder)
    unlisted = {path.name for path in source.iterdir() if path.is_dir()} - {
        path.name for paths in systems.values() for path in paths
    }
    for name in sorted(unlisted):
        print(f"No system takes the cheats in {name}")

    target.mkdir(parents=True, exist_ok=True)
    with ProcessPoolExecutor() as pool:
        for system, folders in sorted(systems.items()):
            titles, total = defaultdict(list), 0
            extra = read_usrcheat(usrcheat.read_bytes()) if system == "Nintendo DS" else {}
            covered = {code for records, _ in extra.values() for code in [code_set(records)]}
            paths = sorted(path for folder in folders for path in folder.rglob("*.cht"))
            for found in pool.map(read_file, paths, chunksize=32):
                if found and code_set(found[2]) not in covered:
                    titles[found[0]].append(found[1:])
                    total += found[3]
            items = [(title, sum((file[1] for file in sorted(files)), [])) for title, files in titles.items()]
            items += [(title, records) for title, (records, _) in extra.items()]
            total += sum(codes for _, codes in extra.values())
            packed = sorted(pool.map(pack_entry, items, chunksize=16))
            if len({key for key, _, _ in packed}) != len(packed):
                sys.exit(f"Two titles for {system} share a key")
            offset = 16 + 16 * len(packed)
            book = [MAGIC + struct.pack("<2I", VERSION, len(packed))]
            for key, body, size in packed:
                book.append(struct.pack("<4I", key, offset, len(body), size))
                offset += len(body)
            book += [body for _, body, _ in packed]
            (target / f"{system}.book").write_bytes(b"".join(book))
            print(f"{system}: {len(items)} titles, {total} codes, {offset // 1024} KB")


if __name__ == "__main__":
    main()
