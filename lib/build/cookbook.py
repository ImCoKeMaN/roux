import fnmatch
import glob
import os
import re
import shlex
import shutil
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
FULL = "mustardos"
GROUPS = ("emulator", "application", "libretro")
PLATFORM_SECTION = "packages@"
CAPABILITIES = ("network", "bluetooth", "hdmi", "portmaster", "theme", "application", "external", "retroarch", "pipewire", "device",
                "catalogue", "wallpaper", "video", "background_play", "hook", "chime",
                "colour_filter", "shader", "overlay", "extra_processing", "udev",
                "onscreen", "notification", "level_bar", "loading", "power_effect", "layout", "colour")
# Settings for the image itself, in a cookbook's [image] section, with their defaults
IMAGE_OPTIONS = {"lib32": "yes", "libpack": "yes"}
TITLES = {"emulator": "Emulators", "application": "Applications", "libretro": "Libretro cores"}
SINGLE = {"emulator": "emulator", "application": "application", "libretro": "libretro core"}


def count(group, number):
    return f"{number} {SINGLE[group]}{'' if number == 1 else 's'}"


def sections(path):
    found, current = {"packages": []}, "packages"
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            text = line.split("#", 1)[0].strip()
            if text.startswith("[") and text.endswith("]"):
                current = text[1:-1]
                found.setdefault(current, [])
            elif text:
                found.setdefault(current, []).append(text)
    return found


def set_lines(name, section="packages"):
    for folder in ("sets", "cookbooks"):
        path = os.path.join(ROOT, "packages", folder, name + ".list")
        if os.path.exists(path):
            return sections(path).get(section, [])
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


def platforms():
    return sorted(os.path.basename(os.path.dirname(n)) for n in glob.glob(os.path.join(ROOT, "device/platform/*/platform.conf")))


def need_platform(platform):
    if platform not in platforms():
        sys.exit(f"No platform named {platform}; Roux has {', '.join(platforms())}")


def need_cookbook(name):
    path = os.path.join(ROOT, "packages/cookbooks", name + ".list")
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]*", name) or not os.path.exists(path):
        sys.exit(f"No cookbook named {name}")
    return path


def changes(name, platform):
    lines = side_file(name, PLATFORM_SECTION + platform)
    added = [line for line in lines if not line.startswith("-")]
    return added, [line[1:] for line in lines if line.startswith("-")]


def check(name):
    for section in all_sections(name):
        if not section.startswith(PLATFORM_SECTION):
            continue
        platform = section[len(PLATFORM_SECTION):]
        if platform not in platforms():
            sys.exit(f"{name}.list [{section}]: there is no platform named {platform}")
        added, dropped = changes(name, platform)
        for line in added + dropped:
            if line.startswith("@") or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._+-]*", line):
                sys.exit(f"{name}.list [{section}]: {line!r} must be a package, or -package to leave one out")
        both = sorted(set(added) & set(dropped))
        if both:
            sys.exit(f"{name}.list [{section}]: {both[0]} is both added and left out")


def chosen(name, platform=""):
    result = chosen_everywhere(name)
    if platform:
        need_platform(platform)
        added, dropped = changes(name, platform)
        for group in GROUPS:
            picked = (set(result[group]) - set(dropped)) | set(added)
            result[group] = [package for package in members(group) if package in picked]
    return result


def chosen_everywhere(name):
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


def add_needs(cache, every, selected):
    added = []
    pending = sorted(selected)
    while pending:
        package = pending.pop()
        for need in recipe(cache, package).get("DEPENDS", "").split():
            if need in every and need not in selected:
                selected.add(need)
                pending.append(need)
                added.append(f"{need} (for {package})")
    return added


def save_platform(name, platform, entries):
    path = need_cookbook(name)
    header = f"[{PLATFORM_SECTION}{platform}]"
    with open(path, encoding="utf-8") as handle:
        lines = handle.read().splitlines()

    def heading(line):
        text = line.split("#", 1)[0].strip()
        return text if text.startswith("[") and text.endswith("]") else ""

    def end_of(start):
        end = next((i for i in range(start, len(lines)) if heading(lines[i])), len(lines))
        if end < len(lines):
            while end > start and (not lines[end - 1].strip() or lines[end - 1].lstrip().startswith("#")):
                end -= 1
        return end

    found = next((i for i, line in enumerate(lines) if heading(line) == header), None)
    if found is None:
        others = [i for i, line in enumerate(lines) if heading(line).startswith("[" + PLATFORM_SECTION)]
        found = end_of(others[-1] + 1) if others else end_of(0)
    else:
        end = end_of(found + 1)
        while found and not lines[found - 1].strip():
            found -= 1
        del lines[found:end]
    if entries:
        lines[found:found] = ["", header] + entries
    temporary = path + ".tmp"
    with open(temporary, "w", encoding="utf-8") as handle:
        handle.write("\n".join(lines).strip("\n") + "\n")
    os.replace(temporary, path)


def change_platform(cache, name, platform, args):
    need_cookbook(name)
    need_platform(platform)
    check(name)
    every = {package: group for group in GROUPS for package in members(group)}
    everywhere = {package for picked in chosen(name).values() for package in picked}
    current = {package for picked in chosen(name, platform).values() for package in picked}
    added, dropped = changes(name, platform)
    system = [line for line in added if line not in every] + ["-" + line for line in dropped if line not in every]
    if args == ["--reset"]:
        save_platform(name, platform, [])
        print(f"packages/cookbooks/{name}.list: {platform} now has the same packages as every other platform")
        return
    if args[0] == "--only":
        current, args = set(), args[1:]
    for pattern in args:
        leave_out = pattern.startswith("-")
        matched = [package for package in every if fnmatch.fnmatch(package, pattern[leave_out:])]
        if not matched:
            sys.exit(f"Nothing in {', '.join(GROUPS)} matches {pattern[leave_out:]}")
        current = current - set(matched) if leave_out else current | set(matched)
    needs = add_needs(cache, every, current)
    entries = ["-" + package for package in every if package in everywhere and package not in current]
    entries += [package for package in every if package in current and package not in everywhere]
    save_platform(name, platform, entries + system)
    print(f"Saved packages/cookbooks/{name}.list")
    for line in needs:
        print(f"Added {line}")
    describe(name, platform)


def describe(name, platform):
    added, dropped = changes(name, platform)
    if not added and not dropped:
        print(f"{platform} has the same packages as every other platform")
        return
    print(f"On {platform}:")
    for package in added:
        print(f"  with {package}")
    for package in dropped:
        print(f"  without {package}")


def platform_rows(name):
    need_cookbook(name)
    for platform in platforms():
        added, dropped = changes(name, platform)
        parts = [f"adds {len(added)}"] * bool(added) + [f"leaves out {len(dropped)}"] * bool(dropped)
        print(f"{platform}\t{'changed' if parts else 'same'}\t{', '.join(parts) or 'same as the cookbook'}")


def make(cache, name, picks, invert):
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]*", name) or name in GROUPS or name == FULL or os.path.exists(os.path.join(ROOT, "packages/sets", name + ".list")):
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
    added = add_needs(cache, every, selected)
    os.makedirs(os.path.join(ROOT, "packages/cookbooks"), exist_ok=True)
    existing = os.path.join(ROOT, "packages/cookbooks", name + ".list")
    kept, extra = [], {}
    if os.path.exists(existing):
        found = sections(existing)
        kept = [line for line in found["packages"] if line.startswith("-")]
        extra = {key: value for key, value in found.items() if key != "packages" and value}
    lines = [f"# Roux cookbook {name}: the MustardOS system with the packages below. Made with ./roux cookbook.", ""]
    lines += fixed()
    if kept:
        lines += ["", "# Left out of the system"] + kept
    for group in GROUPS:
        picked = [package for package in members(group) if package in selected]
        if picked:
            lines += ["", f"# {TITLES[group]}"] + picked
    for key, value in extra.items():
        lines += ["", f"[{key}]"] + value
    path = os.path.join(ROOT, "packages/cookbooks", name + ".list")
    with open(path, "w", encoding="utf-8") as handle:
        handle.write("\n".join(lines) + "\n")
    counts = ", ".join(count(g, len([p for p in members(g) if p in selected])) for g in GROUPS)
    print(f"Saved packages/cookbooks/{name}.list: {counts}")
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
    for platform in platforms():
        if any(changes(name, platform)):
            describe(name, platform)


def rows(name, platform=""):
    picked = chosen(name, platform)
    for group in GROUPS:
        for package in members(group):
            print(f"{group}\t{package}\t{'on' if package in picked[group] else 'off'}")


def summary(name):
    picked = chosen(name)
    if name == FULL:
        return "everything: every emulator, application and libretro core"
    changed = [platform for platform in platforms() if any(changes(name, platform))]
    return ", ".join(count(group, len(picked[group])) for group in GROUPS) + (f"; changed for {', '.join(changed)}" if changed else "")


def names(tabs):
    found = [FULL] + [os.path.basename(path)[:-5] for path in sorted(glob.glob(os.path.join(ROOT, "packages/cookbooks", "*.list")))]
    width = max(len(name) for name in found)
    for name in found:
        print(f"{name}\t{summary(name)}" if tabs else f"{name:<{width}}  {summary(name)}")


def all_sections(name):
    for folder in ("sets", "cookbooks"):
        path = os.path.join(ROOT, "packages", folder, name + ".list")
        if os.path.exists(path):
            return sections(path)
    return {}


def side_file(name, kind):
    return all_sections(name).get(kind, [])


def size_option(key):
    for base in ("rootfs_size", "rootfs_min_free"):
        if key == base or (key.startswith(base + "_") and key[len(base) + 1:] in platforms()):
            return base
    return None


def image_option(name, key):
    if key not in IMAGE_OPTIONS and not size_option(key):
        sys.exit(f"[image] has no setting {key}; it takes {', '.join(IMAGE_OPTIONS)}, rootfs_size[_PLATFORM] or rootfs_min_free[_PLATFORM]")
    value = IMAGE_OPTIONS.get(key, "")
    for line in side_file(name, "image"):
        found, sep, given = (part.strip() for part in line.partition("="))
        if sep and size_option(found):
            least = 256 if size_option(found) == "rootfs_size" else 0
            if not given.isdigit() or int(given) < least:
                sys.exit(f"packages/cookbooks/{name}.list [image]: {line!r} needs a size in MiB, {least} or more")
        elif not sep or found not in IMAGE_OPTIONS or given not in ("yes", "no"):
            sys.exit(f"packages/cookbooks/{name}.list [image]: {line!r} is not one of {', '.join(IMAGE_OPTIONS)} = yes or no, "
                     "or rootfs_size[_PLATFORM] or rootfs_min_free[_PLATFORM] = MiB")
        if found == key:
            value = given
    return value


def remove_paths(name, section, root, prefix="", quiet=False):
    removed = 0
    for pattern in side_file(name, section):
        if not pattern.startswith(prefix):
            continue
        if pattern.startswith("/") or ".." in pattern.split("/"):
            sys.exit(f"packages/cookbooks/{name}.list [{section}]: {pattern} must be a path inside the image")
        matches = sorted(glob.glob(os.path.join(root, pattern)))
        if not matches and not quiet:
            print(f"cookbook {name}: nothing matches {pattern}", file=sys.stderr)
        for path in matches:
            if not os.path.realpath(os.path.dirname(path)).startswith(root):
                sys.exit(f"packages/cookbooks/{name}.list [{section}]: {pattern} leaves the image")
            if os.path.isdir(path) and not os.path.islink(path):
                shutil.rmtree(path)
            else:
                os.remove(path)
            removed += 1
    return removed


def moves(name):
    found = []
    for line in side_file(name, "move"):
        source, sep, target = (part.strip().rstrip("/") for part in line.partition("="))
        if not sep or not source or not target or any(part.startswith("/") or ".." in part.split("/") for part in (source, target)):
            sys.exit(f"packages/cookbooks/{name}.list [move]: {line!r} must be FOLDER = FOLDER, both inside the image")
        found.append((source, target))
    return found


def move_folders(name, root):
    moved = 0
    for source, target in moves(name):
        folder, place = os.path.join(root, source), os.path.join(root, target)
        if os.path.realpath(folder) != folder or not os.path.isdir(folder):
            sys.exit(f"packages/cookbooks/{name}.list [move]: {source} is not a folder in the image")
        if os.path.realpath(place) != place or place.startswith(folder + os.sep) or place == folder:
            sys.exit(f"packages/cookbooks/{name}.list [move]: {source} cannot go to {target}")
        shutil.copytree(folder, place, dirs_exist_ok=True, symlinks=True)
        shutil.rmtree(folder)
        moved += 1
    return moved


def apply(name, root):
    root = os.path.realpath(root)
    removed = remove_paths(name, "prune", root)
    moved = move_folders(name, root)
    linked = 0
    for line in side_file(name, "link"):
        path, sep, target = (part.strip() for part in line.partition("="))
        if not sep or not path or not target or path.startswith("/") or ".." in path.split("/") or target.startswith("/"):
            sys.exit(f"packages/cookbooks/{name}.list [link]: {line!r} must be PATH = TARGET, a path inside the image and a relative target")
        link = os.path.join(root, path)
        resolved = os.path.realpath(os.path.join(os.path.dirname(link), target))
        if not resolved.startswith(root + os.sep) or not os.path.exists(resolved):
            sys.exit(f"packages/cookbooks/{name}.list [link]: {target} is not in the image next to {path}")
        if os.path.lexists(link):
            if os.path.isdir(link) and not os.path.islink(link):
                sys.exit(f"packages/cookbooks/{name}.list [link]: {path} is a folder")
            os.remove(link)
        os.symlink(target, link)
        linked += 1
    copied = 0
    assets = os.path.join(ROOT, "packages/cookbooks", name)
    if os.path.isdir(assets):
        for folder, dirs, files in os.walk(assets):
            if folder == assets:
                dirs[:] = [d for d in dirs if not d.startswith("init@")]
            relative = os.path.relpath(folder, assets)
            target = os.path.normpath(os.path.join(root, relative))
            if not (target + os.sep).startswith(root + os.sep):
                sys.exit(f"packages/cookbooks/{name}/{relative} leaves the image")
            os.makedirs(target, exist_ok=True)
            for file in files:
                source = os.path.join(folder, file)
                destination = os.path.join(target, file)
                if os.path.lexists(destination) and (os.path.isdir(destination) and not os.path.islink(destination)):
                    sys.exit(f"packages/cookbooks/{name}/{os.path.join(relative, file)} would replace a folder in the image")
                if os.path.lexists(destination):
                    os.remove(destination)
                shutil.copy2(source, destination, follow_symlinks=False)
                copied += 1
    system = os.path.join(root, "opt/muos/config/system")
    if os.path.isdir(system):
        title = "MustardOS" if name == "mustardos" else " ".join(part[:1].upper() + part[1:] for part in name.split("-"))
        with open(os.path.join(system, "cookbook"), "w", encoding="utf-8") as handle:
            handle.write(title)
    settings = {}
    for line in side_file(name, "capability"):
        key, sep, value = (part.strip() for part in line.partition("="))
        if not sep or key not in CAPABILITIES or value not in ("yes", "no"):
            sys.exit(f"packages/cookbooks/{name}.list [capability]: {line!r} is not one of {', '.join(CAPABILITIES)} = yes or no")
        settings[key] = value
    if settings:
        folder = os.path.join(root, "opt/muos/capability")
        os.makedirs(folder, exist_ok=True)
        for key, value in settings.items():
            with open(os.path.join(folder, key), "w", encoding="utf-8") as handle:
                handle.write("1\n" if value == "yes" else "0\n")
    if removed or moved or linked or copied or settings:
        off = sorted(key for key, value in settings.items() if value == "no")
        print(f"cookbook {name}: removed {removed} paths" + (f", moved {moved}" if moved else "") + (f", relinked {linked}" if linked else "")
              + (f", added {copied} files" if copied else "") + (f"; without {', '.join(off)}" if off else ""))


def main():
    usage = "Usage: cookbook.py CACHE list | show NAME | rows NAME [PLATFORM] | make NAME [--except] PACKAGE... | platform NAME [PLATFORM [--reset | [--only] [-]PACKAGE...]] | remove NAME | option NAME KEY | apply NAME ROOT | modules NAME ROOT | init NAME DIR [PLATFORM]"
    if len(sys.argv) < 3:
        sys.exit(usage)
    cache, command, args = sys.argv[1], sys.argv[2], sys.argv[3:]
    if command in ("list", "summary"):
        names(command == "summary")
    elif command == "show" and args:
        show(args[0])
    elif command == "rows" and args:
        rows(*args[:2])
    elif command == "check" and args:
        check(args[0])
    elif command == "platforms" and len(args) == 1:
        platform_rows(args[0])
    elif command == "platform" and len(args) == 1:
        need_cookbook(args[0])
        for platform in platforms():
            if any(changes(args[0], platform)):
                describe(args[0], platform)
    elif command == "platform" and len(args) == 2:
        need_cookbook(args[0])
        need_platform(args[1])
        describe(*args)
    elif command == "platform" and len(args) > 2:
        change_platform(cache, args[0], args[1], args[2:])
    elif command == "make" and args:
        invert = "--except" in args
        make(cache, args[0], [arg for arg in args[1:] if arg != "--except"], invert)
    elif command == "option" and len(args) == 2:
        print(image_option(args[0], args[1]))
    elif command == "apply" and len(args) == 2:
        apply(args[0], args[1])
    elif command == "modules" and len(args) == 2:
        removed = remove_paths(args[0], "prune", os.path.realpath(args[1]), "lib/modules/", True)
        if removed:
            print(f"cookbook {args[0]}: removed {removed} module paths from the kernel")
    elif command == "prune" and len(args) == 2:
        remove_paths(args[0], "prune", os.path.realpath(args[1]), "", True)
    elif command == "init" and len(args) in (2, 3):
        if len(args) == 3:
            need_platform(args[2])
        removed = remove_paths(args[0], "init", os.path.realpath(args[1]))
        if removed:
            print(f"cookbook {args[0]}: left {removed} paths out of the initial user data")
        if len(args) == 3:
            defaults = os.path.join(ROOT, "packages/cookbooks", args[0], "init@" + args[2])
            if os.path.isdir(defaults):
                shutil.copytree(defaults, args[1], dirs_exist_ok=True, symlinks=True)
    elif command == "remove" and args:
        if not re.fullmatch(r"[a-z0-9][a-z0-9-]*", args[0]):
            sys.exit(f"No cookbook named {args[0]}")
        path = os.path.join(ROOT, "packages/cookbooks", args[0] + ".list")
        if not os.path.exists(path):
            sys.exit(f"No cookbook named {args[0]}")
        os.remove(path)
        assets = os.path.join(ROOT, "packages/cookbooks", args[0])
        had_assets = os.path.isdir(assets)
        if had_assets:
            shutil.rmtree(assets)
        print(f"Removed packages/cookbooks/{args[0]}.list" + (f" and packages/cookbooks/{args[0]}/" if had_assets else ""))
    else:
        sys.exit(usage)


if __name__ == "__main__":
    main()
