import glob
import json
import os
import sys

ROOT = sys.argv[1]
SHARE = os.path.join(ROOT, "opt/muos/share")
CORES = os.path.join(SHARE, "core")
MANIFEST = os.path.join(SHARE, "info/manifest")
SYSTEMS = os.path.join(MANIFEST, "core")
CORE_PARTS = os.path.join(MANIFEST, "libretro")
LAUNCHERS = os.path.join(ROOT, "opt/muos/script/launch")
ORDER = ("catalogue", "lookup", "default", "friendly", "bios", "libretro", "external", "extra", "runtime")


def load(path):
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def save(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    temporary = path + ".tmp"
    with open(temporary, "w", encoding="utf-8") as handle:
        json.dump(data, handle, indent=2, ensure_ascii=False)
        handle.write("\n")
    os.replace(temporary, path)


def flatten(systems):
    found = {}
    for namespace, members in systems.items():
        for name, block in members.items():
            found[f"{namespace}/{name}"] = block
    return found


def say(message):
    print(f"catalogue: {message}", file=sys.stderr)


parts = []
for path in sorted(glob.glob(os.path.join(CORE_PARTS, "*.json"))):
    parts.append((os.path.basename(path)[:-5], path))
for path in sorted(glob.glob(os.path.join(SHARE, "emulator/*/manifest*.json"))):
    parts.append((f"emulator/{os.path.basename(os.path.dirname(path))}/{os.path.basename(path)[:-5]}", path))
if not parts:
    sys.exit(0)

installed = set(os.listdir(CORES)) if os.path.isdir(CORES) else set()
definitions = {}
entries = {}
for owner, path in parts:
    data = load(path)
    for system, block in flatten(data.get("systems", {})).items():
        if "catalogue" in block:
            if system in definitions:
                say(f"{system} is defined by both {definitions[system][0]} and {owner}")
                sys.exit(1)
            definitions[system] = (owner, {key: value for key, value in block.items() if key not in ("libretro", "external")})
        for section in ("libretro", "external"):
            for key, entry in block.get(section, {}).items():
                if section == "libretro" and entry.get("core") not in installed:
                    say(f"left out {system}: {key}, as {entry.get('core')} is not installed")
                    continue
                if section == "external" and os.path.isdir(LAUNCHERS) and entry.get("launcher") \
                        and not os.path.exists(os.path.join(LAUNCHERS, "ext-" + entry["launcher"])):
                    say(f"left out {system}: {key}, as its launcher ext-{entry['launcher']} is not in this rootfs")
                    continue
                target = entries.setdefault(system, {"libretro": {}, "external": {}})[section]
                if key in target:
                    say(f"{system}: {key} is added twice, by {target[key][0]} and {owner}")
                    sys.exit(1)
                target[key] = (owner, entry)

if len(sys.argv) > 2:
    for path in sorted(glob.glob(os.path.join(sys.argv[2], "libretro/*/manifest.json")) + glob.glob(os.path.join(sys.argv[2], "*/manifest*.json"))):
        for system, block in flatten(load(path).get("systems", {})).items():
            if "catalogue" in block and system not in definitions and system in entries:
                owner = os.path.relpath(os.path.dirname(path), sys.argv[2])
                definitions[system] = (owner, {key: value for key, value in block.items() if key not in ("libretro", "external")})
                say(f"{system} is defined by {owner}, which is not installed, so its definition comes from Roux's files")

written = 0
for system in sorted(set(definitions) | set(entries)):
    if system not in definitions:
        say(f"{system} has entries but the core or program that defines it is not in this rootfs, so it was left out")
        continue
    owner, definition = definitions[system]
    found = entries.get(system, {"libretro": {}, "external": {}})
    libretro = {key: entry for key, (_, entry) in sorted(found["libretro"].items(), key=lambda item: (item[1][1].get("name", item[0]).lower(), item[0]))}
    external = {key: entry for key, (_, entry) in found["external"].items()}
    if not libretro and not external:
        say(f"{system} has nothing installed to run it, so it was left out")
        continue
    data = dict(definition)
    if libretro:
        data["libretro"] = libretro
    if external:
        data["external"] = external
    if data.get("default") not in libretro and data.get("default") not in external:
        first = next(iter(libretro or external))
        say(f"{system} default {data.get('default')!r} is not installed, so it is now {first!r}")
        data["default"] = first
    ordered = {key: data[key] for key in ORDER if key in data}
    ordered.update({key: value for key, value in data.items() if key not in ordered})
    save(os.path.join(SYSTEMS, system + ".json"), ordered)
    written += 1

for _, path in parts:
    os.remove(path)
if os.path.isdir(CORE_PARTS):
    os.rmdir(CORE_PARTS)
print(f"catalogue: {written} systems")
