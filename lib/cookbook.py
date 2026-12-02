import fnmatch
import glob
import os
import re
import shlex
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FULL = "mustardos"
GROUPS = ("emulator", "application", "libretro")
TITLES = {"emulator": "Emulators", "application": "Applications", "libretro": "Libretro cores"}
SINGLE = {"emulator": "emulator", "application": "application", "libretro": "libretro core"}


def count(group, number):
    return f"{number} {SINGLE[group]}{'' if number == 1 else 's'}"


def set_lines(name):
    for folder in ("sets", "cookbooks"):
        path = os.path.join(ROOT, folder, name + ".list")
        if os.path.exists(path):
            with open(path, encoding="utf-8") as handle:
                return [line.split("#", 1)[0].strip() for line in handle if line.split("#", 1)[0].strip()]
    sys.exit(f"No set or cookbook named {name}")


def fixed():
    return [line for line in set_lines(FULL) if line.lstrip("@") not in GROUPS]


def members(group):
    return [line for line in set_lines(group) if not line.startswith("@")]


def recipe(cache, name):
    path = os.path.join(cache, name + ".sh")
    fields = {}
    if os.path.exists(path):
        with open(path, encoding="utf-8") as handle:
            for line in handle:
                key, sep, value = line.rstrip("\n").partition("=")
                if sep and key in ("DEPENDS", "NAME") and key not in fields:
                    fields[key] = " ".join(shlex.split(value)) if value else ""
    return fields


def chosen(name):
    if name == FULL:
        return {group: members(group) for group in GROUPS}
    lines = set_lines(name)
    result = {group: [] for group in GROUPS}
    for group in GROUPS:
        if "@" + group in lines:
            result[group] = members(group)
    every = {package: group for group in GROUPS for package in members(group)}
    for line in lines:
        if line in every and line not in result[every[line]]:
            result[every[line]].append(line)
    return result


def make(cache, name, picks, invert):
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]*", name) or name in GROUPS or name == FULL or os.path.exists(os.path.join(ROOT, "sets", name + ".list")):
        sys.exit(f"{name} cannot be a cookbook name: use lower case letters, numbers and dashes, and no set's name")
    every = {package: group for group in GROUPS for package in members(group)}
    selected = set()
    for pattern in picks:
        matched = [package for package in every if fnmatch.fnmatch(package, pattern)]
        if not matched:
            sys.exit(f"Nothing in {', '.join(GROUPS)} matches {pattern}")
        selected.update(matched)
    if invert:
        selected = set(every) - selected
    added = []
    pending = sorted(selected)
    while pending:
        package = pending.pop()
        for need in recipe(cache, package).get("DEPENDS", "").split():
            if need in every and need not in selected:
                selected.add(need)
                pending.append(need)
                added.append(f"{need} (for {package})")
    os.makedirs(os.path.join(ROOT, "cookbooks"), exist_ok=True)
    lines = [f"# Roux cookbook {name}: the MustardOS system with the packages below. Made with ./roux cookbook.", ""]
    lines += fixed()
    for group in GROUPS:
        picked = [package for package in members(group) if package in selected]
        if picked:
            lines += ["", f"# {TITLES[group]}"] + picked
    path = os.path.join(ROOT, "cookbooks", name + ".list")
    with open(path, "w", encoding="utf-8") as handle:
        handle.write("\n".join(lines) + "\n")
    counts = ", ".join(count(g, len([p for p in members(g) if p in selected])) for g in GROUPS)
    print(f"Saved cookbooks/{name}.list: {counts}")
    for line in added:
        print(f"Added {line}")


def show(name):
    picked = chosen(name)
    print(f"{name}: the MustardOS system ({' '.join(fixed())}) with")
    for group in GROUPS:
        total = len(members(group))
        print(f"  {TITLES[group]}: {len(picked[group])} of {total}")
        if len(picked[group]) < total:
            for package in picked[group]:
                print(f"    {package}")


def rows(name):
    picked = chosen(name)
    for group in GROUPS:
        for package in members(group):
            print(f"{group}\t{package}\t{'on' if package in picked[group] else 'off'}")


def summary(name):
    picked = chosen(name)
    if name == FULL:
        return "everything: every emulator, application and libretro core"
    return ", ".join(count(group, len(picked[group])) for group in GROUPS)


def names(tabs):
    found = [FULL] + [os.path.basename(path)[:-5] for path in sorted(glob.glob(os.path.join(ROOT, "cookbooks", "*.list")))]
    width = max(len(name) for name in found)
    for name in found:
        print(f"{name}\t{summary(name)}" if tabs else f"{name:<{width}}  {summary(name)}")


def main():
    usage = "Usage: cookbook.py CACHE list | show NAME | rows NAME | make NAME [--except] PACKAGE... | remove NAME"
    if len(sys.argv) < 3:
        sys.exit(usage)
    cache, command, args = sys.argv[1], sys.argv[2], sys.argv[3:]
    if command in ("list", "summary"):
        names(command == "summary")
    elif command == "show" and args:
        show(args[0])
    elif command == "rows" and args:
        rows(args[0])
    elif command == "make" and args:
        invert = "--except" in args
        make(cache, args[0], [arg for arg in args[1:] if arg != "--except"], invert)
    elif command == "remove" and args:
        path = os.path.join(ROOT, "cookbooks", args[0] + ".list")
        if not os.path.exists(path):
            sys.exit(f"No cookbook named {args[0]}")
        os.remove(path)
        print(f"Removed cookbooks/{args[0]}.list")
    else:
        sys.exit(usage)


if __name__ == "__main__":
    main()
