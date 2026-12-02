import concurrent.futures
import glob
import hashlib
import json
import os
import re
import shlex
import sys
import threading
import time
import urllib.parse
import urllib.request

GROUPS = ["toolchain", "host", "kernel", "base", "application", "mustardos", "emulator", "libretro", "custom"]
AGENT = {"User-Agent": "roux-updates"}
PRERELEASE = re.compile(r"[a-z]", re.I)
NUMBER = re.compile(r"\d+(?:\.\d+)*")
COMMIT = re.compile(r"^[0-9a-f]{7,40}$")
PACKAGE_SITES = ("crates.io", "pypi.org", "rubygems.org", "hackage.haskell.org", "metacpan.org", "npmjs", "pub.dev")
FIELDS = ("RECIPE", "NAME", "VERSION", "SOURCE", "KIND", "EXTRA", "DEPENDS", "HOST_DEPENDS", "FILE")


def read_recipe(path):
    fields = {}
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            key, sep, value = line.rstrip("\n").partition("=")
            if not sep or key not in FIELDS or key in fields:
                continue
            fields[key] = " ".join(shlex.split(value.replace('"$ROUX_ROOT"', "ROOT"))) if value else ""
    recipe = fields.get("RECIPE", "")
    match = re.search(r"/recipes/([^/]+)/", recipe)
    fields["GROUP"] = match.group(1) if match else "?"
    fields["UPSTREAM"] = upstream_of(recipe.replace("ROOT", ROOT))
    fields["CORE"] = bool(re.search(r"/recipes/libretro/[^/]+/libretro-[^/]+\.roux$", recipe))
    return fields


ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def upstream_of(path):
    try:
        with open(path, encoding="utf-8") as handle:
            for line in handle:
                if line.startswith("["):
                    break
                key, sep, value = line.partition("=")
                if sep and key.strip() == "upstream":
                    return value.split()
    except OSError:
        pass
    return []


def recipes(cache):
    found = [read_recipe(path) for path in glob.glob(os.path.join(cache, "*.sh"))]
    unpacked = {word.split("@", 1)[0] for recipe in found for word in recipe.get("EXTRA", "").split()}
    for recipe in found:
        recipe["PINNED"] = recipe["NAME"] in unpacked
    order = {group: index for index, group in enumerate(GROUPS)}
    return sorted(found, key=lambda r: (order.get(r["GROUP"], len(GROUPS)), r["NAME"]))


def short(version):
    return version[:12] if COMMIT.match(version or "") and len(version) == 40 else (version or "-")


def load(path):
    try:
        with open(path, encoding="utf-8") as handle:
            return json.load(handle)
    except (OSError, ValueError):
        return {}


def note(result):
    if not result or result.get("status") not in ("update", "major"):
        return ""
    if result["status"] == "major":
        return f"{result['latest']} (new major)"
    if result.get("commits"):
        return f"newer commits ({short(result['latest'])})"
    return f"{result['latest']} available"


def table(rows, header, cap=36):
    widths = []
    for column in range(len(header)):
        longest = max((len(row[column]) for row in rows), default=0)
        widths.append(max(len(header[column]), min(cap, longest)))

    def line(cells):
        out, drift = "", 0
        for column, cell in enumerate(cells):
            room = max(0, widths[column] - drift)
            out += cell.ljust(room) + "  "
            drift = max(0, len(cell) - room)
        return out.rstrip()

    return "\n".join([line(header), line(["-" * width for width in widths])] + [line(row) for row in rows])


def list_recipes(cache, state_path):
    state = load(state_path).get("results", {})
    rows = [[r["GROUP"], r["NAME"], short(r.get("VERSION", "")), r.get("KIND", "target"), note(state.get(r["NAME"]))]
            for r in recipes(cache)]
    header = ["GROUP", "NAME", "VERSION", "KIND", "UPDATE" if any(row[4] for row in rows) else ""]
    print(table(rows, header))
    checked = load(state_path).get("checked")
    if checked:
        print(f"\nUpdates last checked {checked}. Run ./roux updates to check again.")
    else:
        print("\nRun ./roux updates to check upstream for newer versions.")


def fetch(url, timeout=25):
    request = urllib.request.Request(url, headers=AGENT)
    with urllib.request.urlopen(request, timeout=timeout) as response:
        return response.read()


def git_repo(source):
    parts = urllib.parse.urlsplit(source)
    path = [segment for segment in parts.path.split("/") if segment]
    if parts.netloc in ("github.com", "codeload.github.com") and len(path) >= 2:
        return f"https://github.com/{path[0]}/{path[1].removesuffix('.git')}"
    if parts.netloc.startswith("gitlab.") and "-" in path:
        return f"https://{parts.netloc}/" + "/".join(path[: path.index("-")])
    return None


REFS = {}
REFS_LOCK = threading.Lock()


def git_refs(repo):
    with REFS_LOCK:
        if repo in REFS:
            return REFS[repo]
    refs = {}
    data = fetch(f"{repo}.git/info/refs?service=git-upload-pack")
    position = 0
    while position + 4 <= len(data):
        size = int(data[position:position + 4], 16)
        if size == 0:
            position += 4
            continue
        line = data[position + 4:position + size].decode("utf-8", "replace").split("\0")[0].strip()
        position += size
        if line.startswith("#") or " " not in line:
            continue
        sha, ref = line.split(" ", 1)
        refs[ref] = sha
    with REFS_LOCK:
        REFS[repo] = refs
    return refs


def version_of(text):
    clean = text.replace("_", ".")
    match = NUMBER.search(clean)
    if not match:
        return None
    number = tuple(int(part) for part in match.group(0).split("."))
    tail = clean[match.end():]
    patch = re.match(r"p(\d+)$|([a-z])$", tail)
    if patch:
        return clean[: match.start()], number + (int(patch.group(1)) if patch.group(1) else ord(patch.group(2)) - 96,)
    if PRERELEASE.search(tail.lstrip("-.").split("-")[0] or ""):
        return None
    return clean[: match.start()], number


def newest_tag(refs, current, only=""):
    mine = version_of(current)
    if not mine:
        return None
    tags = {}
    for ref in refs:
        if ref.startswith("refs/tags/" + only):
            tag = ref[len("refs/tags/"):].removesuffix("^{}")
            parsed = version_of(tag)
            if parsed:
                tags[tag] = parsed
    prefixes = {prefix for prefix, number in tags.values() if number == mine[1]}
    candidates = [(number, tag) for tag, (prefix, number) in tags.items()
                  if (prefix in prefixes if prefixes else prefix.lower() in ("", "v", "release-", "version-"))
                  and len(number) >= min(2, len(mine[1]))]
    if not candidates:
        return None
    number, tag = max(candidates)
    return number, re.sub(r"^\D*", "", tag).replace("_", ".")


def anitya(name, source):
    query = urllib.parse.urlencode({"name": name})
    items = json.loads(fetch(f"https://release-monitoring.org/api/v2/projects/?{query}")).get("items", [])
    host = ".".join(urllib.parse.urlsplit(source).netloc.split(".")[-2:])
    ranked = []
    for item in items:
        if not item.get("stable_versions"):
            continue
        score = 0
        if item.get("name", "").lower() == name.lower():
            score += 2
        where = (item.get("homepage") or "") + (item.get("version_url") or "")
        if host and host in where:
            score += 1
        if any(site in where for site in PACKAGE_SITES) and not any(site in source for site in PACKAGE_SITES):
            score -= 3
        ranked.append((score, item))
    if not ranked:
        return None
    ranked.sort(key=lambda pair: -pair[0])
    return ranked[0][1]["stable_versions"][0]


def compare(mine, theirs):
    if theirs <= mine:
        return "current"
    return "major" if theirs[0] > mine[0] else "update"


def check(recipe):
    name, version, source = recipe["NAME"], recipe.get("VERSION", ""), recipe.get("SOURCE", "")
    base = {"current": version}
    if recipe.get("KIND") in ("meta",) or not source or not version:
        return {**base, "status": "skipped", "why": "no upstream source"}
    if recipe.get("PINNED"):
        return {**base, "status": "skipped", "why": "pinned by the recipe that unpacks it"}
    if "crates.io" in source:
        return {**base, "status": "skipped", "why": "pinned by Cargo.lock"}
    upstream = recipe.get("UPSTREAM", [])
    if upstream == ["none"]:
        return {**base, "status": "skipped", "why": "upstream = none"}
    only = ""
    repo = git_repo(source)
    if upstream and upstream[0].startswith("https://"):
        repo = upstream[0].removesuffix(".git")
        only = upstream[1] if len(upstream) > 1 else ""
    try:
        if repo:
            refs = git_refs(repo)
            if COMMIT.match(version):
                branch = only[len("branch:"):] if only.startswith("branch:") else ""
                head = refs.get(f"refs/heads/{branch}" if branch else "HEAD")
                if not head:
                    return {**base, "status": "unknown", "why": f"no {branch or 'HEAD'} branch", "via": repo}
                if head.startswith(version) or version.startswith(head):
                    return {**base, "status": "current", "latest": head, "via": repo}
                return {**base, "status": "update", "latest": head, "commits": True, "via": repo}
            found = newest_tag(refs, version, only)
            if found:
                return {**base, "status": compare(version_of(version)[1], found[0]), "latest": found[1], "via": repo}
            if upstream:
                return {**base, "status": "unknown", "why": "no matching release tag"}
        project = upstream[1] if upstream and upstream[0] == "release-monitoring" else re.sub(r"^host-", "", name)
        latest = anitya(project, source)
        if not latest:
            return {**base, "status": "unknown", "why": "no release found"}
        mine, theirs = version_of(version), version_of(latest)
        if not mine or not theirs:
            return {**base, "status": "unknown", "why": f"cannot compare with {latest}"}
        return {**base, "status": compare(mine[1], theirs[1]), "latest": latest, "via": "release-monitoring.org"}
    except Exception as error:
        return {**base, "status": "unknown", "why": f"{type(error).__name__}: {error}"[:120]}


def check_all(cache, state_path, names):
    every = recipes(cache)
    chosen = [r for r in every if not names or r["NAME"] in names]
    missing = set(names) - {r["NAME"] for r in chosen}
    if missing:
        sys.exit(f"No recipe named {' '.join(sorted(missing))}")
    state = load(state_path)
    results = state.get("results", {})
    total, done = len(chosen), 0
    print(f"Checking {total} recipes against upstream", flush=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=16) as pool:
        futures = {pool.submit(check, recipe): recipe for recipe in chosen}
        for future in concurrent.futures.as_completed(futures):
            recipe = futures[future]
            results[recipe["NAME"]] = future.result()
            done += 1
            if done % 25 == 0 or done == total:
                print(f"Checked {done} of {total} ({done * 100 // total}%)", flush=True)
    print()
    stamp = time.strftime("%Y-%m-%d %H:%M")
    os.makedirs(os.path.dirname(state_path), exist_ok=True)
    with open(state_path + ".new", "w", encoding="utf-8") as handle:
        json.dump({"checked": stamp, "results": results}, handle, indent=1, sort_keys=True)
    os.replace(state_path + ".new", state_path)
    report(chosen, results)


def report(chosen, results):
    majors = [r for r in chosen if results[r["NAME"]]["status"] == "major"]
    updates = [r for r in chosen if results[r["NAME"]]["status"] == "update"]
    unknown = [r for r in chosen if results[r["NAME"]]["status"] == "unknown"]
    current = [r for r in chosen if results[r["NAME"]]["status"] == "current"]
    skipped = [r for r in chosen if results[r["NAME"]]["status"] == "skipped"]
    if updates:
        print("These recipes could be updated:\n")
        rows = [[r["GROUP"], r["NAME"], short(r["VERSION"]), short(results[r["NAME"]]["latest"]),
                 "new commits" if results[r["NAME"]].get("commits") else "release"] for r in updates]
        print(table(rows, ["GROUP", "NAME", "RECIPE", "UPSTREAM", "KIND"]))
        print("\nChange version and sha256 in the recipe, then rebuild it.")
    else:
        print("Every checked recipe is at its latest release within its major version.")
    if majors:
        print("\nNew major versions, which may break what depends on them:\n")
        rows = [[r["GROUP"], r["NAME"], short(r["VERSION"]), results[r["NAME"]]["latest"]] for r in majors]
        print(table(rows, ["GROUP", "NAME", "RECIPE", "UPSTREAM"]))
    if unknown:
        print("\nCould not check:\n")
        print(table([[r["GROUP"], r["NAME"], results[r["NAME"]].get("why", "")] for r in unknown], ["GROUP", "NAME", "WHY"]))
    print(f"\n{len(updates)} to update, {len(majors)} new major versions, {len(current)} current, "
          f"{len(unknown)} not checked, {len(skipped)} skipped")
    if unknown:
        print("Add upstream = to a recipe to say where to check: a git URL with an optional tag prefix, "
              "release-monitoring NAME, or none.")


def menu_rows(cache, state_path):
    state = load(state_path).get("results", {})
    for r in recipes(cache):
        update = note(state.get(r["NAME"]))
        print(f"{r['NAME']}\t{short(r.get('VERSION', '')):<15} {r['GROUP']:<9} {update}".rstrip())


def roux_text(recipe):
    path = recipe["RECIPE"].replace("ROOT", ROOT)
    with open(path, encoding="utf-8") as handle:
        return path, handle.read()


def top_value(text, key):
    for line in text.split("\n"):
        if line.startswith("["):
            break
        name, sep, value = line.partition("=")
        if sep and name.strip() == key:
            return value.strip()
    return ""


def find(cache, name):
    for recipe in recipes(cache):
        if recipe["NAME"] == name:
            return recipe
    sys.exit(f"No recipe named {name}")


def show(cache, state_path, name):
    recipe = find(cache, name)
    path, text = roux_text(recipe)
    result = load(state_path).get("results", {}).get(name)
    lines = [
        f"Version   {recipe.get('VERSION') or '-'}",
        f"Group     {recipe['GROUP']}, {recipe.get('KIND', 'target')}",
        f"Recipe    {os.path.relpath(path, ROOT)}",
    ]
    if recipe.get("SOURCE"):
        lines.append(f"Source    {recipe['SOURCE']}")
    needs = " ".join(word for word in (recipe.get("DEPENDS", "") + " " + recipe.get("HOST_DEPENDS", "")).split() if word != "toolchain")
    if needs:
        lines.append(f"Needs     {fit_words(needs, 12)}")
    if recipe.get("EXTRA"):
        lines.append(f"Unpacks   {len(recipe['EXTRA'].split())} pinned sources")
    users = sorted(other["NAME"] for other in recipes(cache)
                   if name in (other.get("DEPENDS", "") + " " + other.get("HOST_DEPENDS", "")).split()
                   or name in [word.split("@", 1)[0] for word in other.get("EXTRA", "").split()])
    if users:
        lines.append(f"Needed by {fit_words(' '.join(users), 12)}")
    if recipe.get("PINNED"):
        lines.append("Pinned    by the recipe that unpacks it")
    if result:
        checked = load(state_path).get("checked", "")
        status = {"update": f"{short(result.get('latest', ''))} is available",
                  "major": f"{result.get('latest')} is a new major version",
                  "current": "up to date", "skipped": f"not checked, {result.get('why', '')}",
                  "unknown": f"could not check, {result.get('why', '')}"}[result["status"]]
        if result.get("commits") and result["status"] == "update":
            status = f"newer commits upstream, {short(result['latest'])}"
        lines.append(f"Upstream  {status} (checked {checked})")
    else:
        lines.append("Upstream  not checked yet")
    notes = top_value(text, "notes")
    if notes:
        lines.append("")
        lines.append(notes if len(notes) < 400 else notes[:397] + "...")
    print("\n".join(lines))
    if os.environ.get("ROUX_MENU_ACTIONS"):
        print(f"ACTIONS {' '.join(actions(recipe, result, text))}", file=sys.stderr)


def fit_words(text, limit):
    words = text.split()
    return " ".join(words[:limit]) + (f" and {len(words) - limit} more" if len(words) > limit else "")


def actions(recipe, result, text):
    out = ["check"]
    if result and result["status"] in ("update", "major") and top_value(text, "version") and not top_value(text, "repo"):
        out.append("update")
    if recipe.get("KIND") in ("target", "host", "toolchain") and not recipe.get("PINNED"):
        out.append("build")
    return out


def fill(template, version):
    return template.replace("{version}", version).replace("{major}", version.split(".")[0])


def bump(cache, state_path, name, sources):
    recipe = find(cache, name)
    state = load(state_path)
    result = state.get("results", {}).get(name)
    if not result or result["status"] not in ("update", "major"):
        sys.exit(f"No update is known for {name}. Run ./roux updates {name} first")
    path, text = roux_text(recipe)
    old, new = top_value(text, "version"), result["latest"]
    url = top_value(text, "url")
    if not old or not url:
        sys.exit(f"{name} has no version and url to change")
    if "{version}" not in url:
        sys.exit(f"{name}'s url does not use {{version}}, so change it by hand")
    file_template = top_value(text, "file") or url.rsplit("/", 1)[1]
    link, target = fill(url, new), fill(file_template, new)
    print(f"Updating {name} from {short(old)} to {short(new)}", flush=True)
    print(f"Downloading {link}", flush=True)
    part = os.path.join(sources, target + ".part")
    digest = hashlib.sha256()
    try:
        request = urllib.request.Request(link, headers=AGENT)
        with urllib.request.urlopen(request, timeout=60) as response, open(part, "wb") as out:
            total = int(response.headers.get("Content-Length") or 0)
            got, shown = 0, -1
            while True:
                block = response.read(1 << 20)
                if not block:
                    break
                out.write(block)
                digest.update(block)
                got += len(block)
                if total >= 4 << 20 and got * 100 // total != shown:
                    shown = got * 100 // total
                    if shown % 5 == 0:
                        print(f"Downloaded {got >> 20} of {total >> 20} MiB ({shown}%)", flush=True)
    except Exception as error:
        if os.path.exists(part):
            os.remove(part)
        sys.exit(f"Could not download {link}: {error}. The recipe is unchanged; its url may need changing by hand")
    os.replace(part, os.path.join(sources, target))
    sha = digest.hexdigest()
    lines = text.split("\n")
    for index, line in enumerate(lines):
        if line.startswith("["):
            break
        key = line.partition("=")[0].strip()
        if key == "version":
            lines[index] = f"version = {new}"
        elif key == "sha256":
            lines[index] = f"sha256 = {sha}"
    with open(path, "w", encoding="utf-8") as handle:
        handle.write("\n".join(lines))
    print(f"version = {new}\nsha256 = {sha}")
    if recipe["CORE"]:
        manifest = os.path.join(ROOT, "files", "libretro", name[len("libretro-"):], "manifest.json")
        try:
            with open(manifest, encoding="utf-8") as handle:
                data = json.load(handle)
            if data.get("commit") == old:
                data["commit"] = new
                with open(manifest, "w", encoding="utf-8") as handle:
                    json.dump(data, handle, indent=2, ensure_ascii=False)
                    handle.write("\n")
                print(f"Updated the commit in {os.path.relpath(manifest, ROOT)}")
        except (OSError, ValueError):
            pass
        if recipe.get("EXTRA"):
            print("Its submodule sources stay pinned where they were. If the build fails, they may need the new commit's pins.")
    state["results"][name] = {"current": new, "latest": new, "status": "current", "via": result.get("via", "")}
    with open(state_path + ".new", "w", encoding="utf-8") as handle:
        json.dump(state, handle, indent=1, sort_keys=True)
    os.replace(state_path + ".new", state_path)
    print("The sha256 is the download's own. Compare it with any checksum upstream publishes before releasing.")
    print(f"Rebuild with ./roux build {name}")


def main():
    if len(sys.argv) < 4 or sys.argv[1] not in ("list", "check", "report", "rows", "show", "bump"):
        sys.exit("Usage: recipes.py list|check|report|rows|show|bump CACHE STATE [RECIPE]... [SOURCES]")
    command, cache, state_path, names = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
    if command == "rows":
        menu_rows(cache, state_path)
    elif command == "show":
        show(cache, state_path, names[0])
    elif command == "bump":
        bump(cache, state_path, names[0], names[1])
    elif command == "list":
        list_recipes(cache, state_path)
    elif command == "check":
        check_all(cache, state_path, names)
    else:
        results = load(state_path).get("results", {})
        chosen = [r for r in recipes(cache) if r["NAME"] in results and (not names or r["NAME"] in names)]
        if not chosen:
            sys.exit("No update check yet. Run ./roux updates")
        report(chosen, results)


if __name__ == "__main__":
    main()
