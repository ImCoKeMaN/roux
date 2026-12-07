import json
import os
import re
import shlex
import sys

KINDS = {"target", "host", "toolchain", "source", "meta"}
STYLES = {"autotools", "meson", "cmake", "make", "custom", "libretro"}
STEPS = ["configure", "build", "install", "post_install"]
SECTIONS = set(STEPS) | {"options"}
KEYS = {"version", "version_from", "url", "file", "sha256", "kind", "style", "depends", "host_depends", "extra", "optimise", "lto", "per_platform", "strip", "rootfs", "repo", "sysroot", "makefile", "target", "outputs", "upstream", "hold", "optional"}
OPTIMISE = {"default", "speed"}
SECTION = re.compile(r"^\[([a-z_]+)(?:@([a-z0-9_]+))?\]$")
SHA_FOR = re.compile(r"^sha256@([0-9A-Za-z.+_-]+)$")


def scopes():
    root = os.environ.get("ROUX_ROOT", ".")
    found = set()
    for folder in ("arch", "platform"):
        directory = os.path.join(root, "config", folder)
        if os.path.isdir(directory):
            found |= {entry[:-5] for entry in os.listdir(directory) if entry.endswith(".conf")}
    return found


KNOWN_SCOPES = scopes()


def expandable(word):
    return '"' + word.replace("\\", "\\\\").replace('"', '\\"').replace("`", "\\`") + '"'


class RecipeError(Exception):
    pass


def fail(path, message):
    raise RecipeError(f"{path}: {message}")


def read_roux(path):
    fields = {}
    hashes = {}
    sections = {}
    current = None

    with open(path, encoding="utf-8") as handle:
        for number, raw in enumerate(handle, 1):
            line = raw.rstrip("\n")
            match = SECTION.match(line)
            if match:
                if match.group(2) and match.group(1) != "options":
                    fail(path, f"line {number}: only [options] can be limited to an architecture or platform")
                if match.group(1) not in SECTIONS:
                    fail(path, f"line {number}: unknown section [{match.group(1)}]")
                current = match.group(1) + (f"@{match.group(2)}" if match.group(2) else "")
                if current in sections:
                    fail(path, f"line {number}: section [{current}] appears twice")
                sections[current] = []
                continue

            if current is not None:
                sections[current].append(line)
                continue

            if not line.strip() or line.lstrip().startswith("#"):
                continue
            if "=" not in line:
                fail(path, f"line {number}: expected key = value")
            key, value = (part.strip() for part in line.split("=", 1))
            sha_for = SHA_FOR.match(key)
            if sha_for:
                hashes[sha_for.group(1)] = value
                continue
            if key not in KEYS:
                fail(path, f"line {number}: unknown key {key}")
            if key in fields:
                fail(path, f"line {number}: {key} appears twice")
            fields[key] = value

    for name, lines in sections.items():
        while lines and not lines[-1].strip():
            lines.pop()
        while lines and not lines[0].strip():
            lines.pop(0)

    recipe = {key: fields[key] for key in ("version", "version_from", "kind", "style", "upstream", "optimise", "lto", "per_platform", "strip", "rootfs", "repo", "sysroot", "makefile", "target", "optional") if key in fields}
    for key in ("depends", "host_depends", "extra", "outputs"):
        if key in fields:
            recipe[key] = fields[key].split()
    source = {key: fields[key] for key in ("url", "file", "sha256") if key in fields}
    if hashes:
        if "sha256" in source:
            fail(path, "use either sha256 or sha256@VERSION, not both")
        source["sha256"] = hashes
    if source:
        recipe["source"] = source
    for section, lines in sections.items():
        if section == "options" or section.startswith("options@"):
            recipe[section] = [line.strip() for line in lines if line.strip()]
    steps = {step: sections[step] for step in STEPS if step in sections}
    if steps:
        recipe["steps"] = steps
    return recipe


def read_json(path):
    try:
        with open(path, encoding="utf-8") as handle:
            recipe = json.load(handle)
    except json.JSONDecodeError as error:
        fail(path, f"invalid JSON: {error}")
    if not isinstance(recipe, dict):
        fail(path, "a recipe must be a JSON object")
    return recipe


def words(path, value, field):
    if value is None:
        return []
    if not isinstance(value, list) or not all(isinstance(item, str) for item in value):
        fail(path, f"{field} must be a list of strings")
    return value


def source_name(template, version):
    return (template.replace("{version}", version)
            .replace("{version_underscore}", version.replace(".", "_"))
            .replace("{version_compact}", version.replace(".", ""))
            .replace("{major}", version.split(".")[0])
            .replace("{series}", ".".join(version.split(".")[:2])))


def parse(path):
    lines = []
    base = os.path.basename(path)
    name, extension = os.path.splitext(base)
    recipe = read_json(path) if extension == ".json" else read_roux(path)

    version = recipe.get("version", "")
    if "version_from" in recipe:
        version = os.environ.get(recipe["version_from"], "")
        if not version:
            fail(path, f"{recipe['version_from']} is not set by the architecture config")

    kind = recipe.get("kind", "target")
    if kind not in KINDS:
        fail(path, f"kind must be one of {', '.join(sorted(KINDS))}")

    style = recipe.get("style", "custom" if set(recipe.get("steps") or {}) & {"configure", "build", "install"} else "autotools")
    if style not in STYLES:
        fail(path, f"style must be one of {', '.join(sorted(STYLES))}")

    source = recipe.get("source") or {}
    url = source_name(source.get("url", ""), version)
    file = source_name(source.get("file", url.rsplit("/", 1)[-1]), version)
    sha256 = source.get("sha256", "")
    if isinstance(sha256, dict):
        sha256 = sha256.get(version, "")
    if file and len(sha256) != 64:
        fail(path, f"no sha256 for {file}")

    arch = os.environ.get("ROUX_ARCH", "")
    platform = os.environ.get("ROUX_PLATFORM", "")
    options = words(path, recipe.get("options"), "options")
    for scope in (arch, platform):
        if scope:
            options = options + words(path, recipe.get(f"options@{scope}"), f"options@{scope}")
    for key in recipe:
        if key.startswith("options@") and key[8:] not in KNOWN_SCOPES:
            fail(path, f"[{key}] names no known architecture or platform")

    values = {
        "NAME": name,
        "VERSION": version,
        "SOURCE": url,
        "FILE": file,
        "SHA256": sha256,
        "KIND": kind,
        "STYLE": style,
        "DEPENDS": " ".join(words(path, recipe.get("depends"), "depends")),
        "HOST_DEPENDS": " ".join(words(path, recipe.get("host_depends"), "host_depends")),
        "EXTRA": " ".join(words(path, recipe.get("extra"), "extra")),
        "OPTS": " ".join(expandable(word) for word in options),
        "PLATFORM_OPTIONS": "1" if platform and (f"options@{platform}" in recipe or recipe.get("per_platform") == "yes") else "0",
    }
    optimise = recipe.get("optimise", "default")
    if optimise not in OPTIMISE:
        fail(path, f"optimise must be one of {', '.join(sorted(OPTIMISE))}")
    lto = recipe.get("lto", "no")
    if lto not in ("yes", "no"):
        fail(path, "lto must be yes or no")
    if optimise != "default":
        values["OPTIMISE"] = optimise
    if lto == "yes":
        values["LTO"] = "1"
    if recipe.get("sysroot", "yes") not in ("yes", "no"):
        fail(path, "sysroot must be yes or no")
    if recipe.get("sysroot") == "no":
        values["NO_SYSROOT"] = "1"
    if recipe.get("repo"):
        if url:
            fail(path, "a recipe takes its source from url or from repo, not both")
        if not re.fullmatch(r"[a-z0-9._-]+", recipe["repo"]):
            fail(path, "repo must name a repository folder under ROUX_REPO_ROOT")
        values["REPO"] = recipe["repo"]
    if recipe.get("rootfs", "yes") not in ("yes", "no"):
        fail(path, "rootfs must be yes or no")
    if recipe.get("rootfs") == "no":
        values["BUILD_ONLY"] = "1"
    if recipe.get("strip", "yes") not in ("yes", "no"):
        fail(path, "strip must be yes or no")
    if recipe.get("strip") == "no":
        values["NO_STRIP"] = "1"
    if style == "libretro":
        values["MAKEFILE"] = recipe.get("makefile", "")
        values["MAKE_TARGET"] = recipe.get("target", "")
        values["OUTPUTS"] = " ".join(words(path, recipe.get("outputs"), "outputs"))
        if not recipe.get("makefile"):
            fail(path, "a libretro recipe names its makefile, or none when its own steps build it")
        if not recipe.get("outputs"):
            fail(path, "a libretro recipe lists its outputs")
    elif any(key in recipe for key in ("makefile", "target", "outputs")):
        fail(path, "makefile, target and outputs belong to libretro recipes")
    for word in words(path, recipe.get("extra"), "extra"):
        if "@" in word and not re.fullmatch(r"[A-Za-z0-9._+-]+@[A-Za-z0-9._/+-]+", word):
            fail(path, f"extra {word} must be recipe@path")
        if "@" in word and (".." in word.split("@", 1)[1].split("/") or word.split("@", 1)[1].startswith("/")):
            fail(path, f"extra {word} must unpack inside the source")
    for word in recipe.get("optional", "").split():
        if word not in values["DEPENDS"].split():
            fail(path, f"optional {word} must also be in depends")
    upstream = recipe.get("upstream", "").split()
    if upstream and not (upstream == ["none"] or (upstream[0] == "release-monitoring" and len(upstream) == 2)
                         or (upstream[0].startswith("https://") and len(upstream) <= 2)):
        fail(path, "upstream is none, release-monitoring NAME, or a git URL with an optional tag prefix or branch:NAME")
    if recipe.get("per_platform", "no") not in ("yes", "no"):
        fail(path, "per_platform must be yes or no")
    if "buildroot.net" in url or "buildroot.org" in url:
        fail(path, "sources come from upstream, never Buildroot's mirror")
    banned = [item for item in [name] + values["DEPENDS"].split() + values["HOST_DEPENDS"].split() if "systemd" in item]
    if banned:
        fail(path, "systemd is never part of MustardOS")

    for key, value in values.items():
        lines.append(f"{key}={shlex.quote(value)}")

    steps = recipe.get("steps") or {}
    if not isinstance(steps, dict) or set(steps) - set(STEPS):
        fail(path, f"steps may only hold {', '.join(STEPS)}")
    for step in STEPS:
        if step not in steps:
            continue
        body = "\n".join(words(path, steps[step], f"steps.{step}")) or ":"
        lines.append(f"do_{step}() {{\n{body}\n}}")
    return "\n".join(lines) + "\n"


def refresh(cache, root, depends):
    os.makedirs(cache, exist_ok=True)
    newest = max([os.path.getmtime(__file__)] + [os.path.getmtime(item) for item in depends if os.path.exists(item)])
    seen = {}
    groups = os.listdir(os.path.join(root, "recipes"))
    for group in sorted(groups, key=lambda group: (group != "custom", group)):
        folder = os.path.join(root, "recipes", group)
        if not os.path.isdir(folder):
            continue
        entries = []
        for directory, folders, files in os.walk(folder):
            folders.sort()
            entries += [os.path.join(directory, entry) for entry in files if entry.endswith(".roux")]
        for path in sorted(entries):
            name = os.path.basename(path)[:-5]
            if name in seen:
                if os.path.relpath(seen[name], os.path.join(root, "recipes")).split(os.sep)[0] == "custom":
                    continue
                raise RecipeError(f"{path}: another recipe is already named {name} ({seen[name]})")
            seen[name] = path
    for name, path in seen.items():
        target = os.path.join(cache, name + ".sh")
        relative = os.path.relpath(path, root)
        origin = 'RECIPE="$ROUX_ROOT"/' + shlex.quote(relative) + "\n"
        if os.path.exists(target) and os.path.getmtime(target) >= max(newest, os.path.getmtime(path)):
            with open(target, encoding="utf-8") as handle:
                if handle.readline() == origin:
                    continue
        text = parse(path)
        temporary = f"{target}.{os.getpid()}"
        with open(temporary, "w", encoding="utf-8") as handle:
            handle.write(origin + text)
        os.replace(temporary, target)
    for entry in os.listdir(cache):
        if entry.endswith(".sh") and entry[:-3] not in seen:
            os.remove(os.path.join(cache, entry))


def main():
    try:
        if sys.argv[1] == "--cache":
            refresh(sys.argv[2], sys.argv[3], sys.argv[4:])
        else:
            sys.stdout.write(parse(sys.argv[1]))
    except RecipeError as error:
        sys.exit(str(error))


if __name__ == "__main__":
    main()
