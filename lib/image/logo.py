import gzip
import json
import struct
import sys
import zlib

SIGNATURE = b"\x89PNG\r\n\x1a\n"
CHANNELS = {2: 3, 6: 4}
FILE_MODE = 0o100644


def read_png(path):
    with open(path, "rb") as handle:
        data = handle.read()
    if data[:8] != SIGNATURE:
        sys.exit(f"{path} is not a PNG")
    offset, packed, header = 8, b"", None
    while offset < len(data):
        size, kind = struct.unpack_from(">I4s", data, offset)
        body = data[offset + 8:offset + 8 + size]
        offset += size + 12
        if kind == b"IHDR":
            header = struct.unpack(">IIBBBBB", body)
        elif kind == b"IDAT":
            packed += body
    width, height, depth, colour, _, _, interlaced = header
    if depth != 8 or colour not in CHANNELS or interlaced:
        sys.exit(f"{path} has to be an 8-bit RGB or RGBA picture without interlacing")
    return width, height, CHANNELS[colour], unfilter(zlib.decompress(packed), width * CHANNELS[colour], height, CHANNELS[colour])


def unfilter(raw, stride, height, step):
    rows, above = [], bytearray(stride)
    for y in range(height):
        start = y * (stride + 1)
        kind, row = raw[start], bytearray(raw[start + 1:start + 1 + stride])
        for x in range(stride):
            left = row[x - step] if x >= step else 0
            up = above[x]
            corner = above[x - step] if x >= step else 0
            if kind == 1:
                guess = left
            elif kind == 2:
                guess = up
            elif kind == 3:
                guess = (left + up) // 2
            elif kind == 4:
                near = left + up - corner
                guess = min((left, up, corner), key=lambda value: abs(near - value))
            else:
                guess = 0
            row[x] = (row[x] + guess) & 0xFF
        rows.append(row)
        above = row
    return rows


def on_black(row, step):
    if step == 3:
        return [bytes(row[x:x + 3]) for x in range(0, len(row), 3)]
    return [bytes((value * row[x + 3] + 127) // 255 for value in row[x:x + 3]) for x in range(0, len(row), 4)]


def turn(rows, degrees):
    if degrees == 90:
        return [list(row) for row in zip(*rows[::-1])]
    if degrees == 180:
        return [row[::-1] for row in rows[::-1]]
    if degrees == 270:
        return [list(row) for row in zip(*rows)][::-1]
    return rows


def entry(name, mode, body):
    name = name.encode() + b"\0"
    fields = (0, mode, 0, 0, 1, 0, len(body), 0, 0, 0, 0, len(name), 0)
    head = b"070701" + b"".join(b"%08x" % field for field in fields) + name
    return head + bytes(-len(head) % 4) + body + bytes(-len(body) % 4)


def main():
    if len(sys.argv) != 4:
        sys.exit("Usage: logo.py RAMDISK PICTURE SETTINGS")
    ramdisk, picture, settings = sys.argv[1:]
    with open(settings, encoding="utf-8") as handle:
        screen = json.load(handle)["screen"]
    size = screen.get("internal", screen)
    width, height, step, rows = read_png(picture)
    if (width, height) != (size["width"], size["height"]):
        sys.exit(f"{picture} is {width}x{height} and the screen is {size['width']}x{size['height']}")
    rows = turn([on_black(row, step) for row in rows], screen.get("splash_rotate") or 0)
    body = b"P6\n%d %d\n255\n" % (len(rows[0]), len(rows)) + b"".join(b"".join(row) for row in rows)
    archive = entry("logo.ppm", FILE_MODE, body) + entry("TRAILER!!!", 0, b"")
    with open(ramdisk, "ab") as handle:
        handle.write(gzip.compress(archive, 9, mtime=0))


if __name__ == "__main__":
    main()
