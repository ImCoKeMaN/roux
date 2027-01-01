import hashlib
import os
import re
import shlex
import stat
import subprocess
import sys

FIELDS = ("RECIPE", "NAME", "KIND", "STYLE", "DEPENDS", "HOST_DEPENDS", "EXTRA", "PLATFORM_OPTIONS", "BOARD_OPTIONS", "REPO", "READS", "BUILD_ONLY")


def by_time(folder):
    found = []
    for name in sorted(os.listdir(folder.encode())):
        try:
            info = os.lstat(os.path.join(folder.encode(), name))
            found.append(name + f" {info.st_size} {info.st_mtime_ns}".encode())
        except OSError:
            found.append(name + b" missing")
    return found


def by_contents(folder):
    def names(*options):
        found = subprocess.run(["git", "-C", folder, "ls-files", "-z", *options], capture_output=True, check=True).stdout
        return set(found.split(b"\0")) - {b""}

    try:
        kept, changed = names("--stage"), names("--modified", "--others", "--exclude-standard")
    except (OSError, subprocess.CalledProcessError):
        return None
    found = [line for line in kept if line.partition(b"\t")[2] not in changed]
    for name in changed:
        path = os.path.join(folder.encode(), name)
        try:
            info = os.lstat(path)
            if stat.S_ISLNK(info.st_mode):
                state = b"link " + os.readlink(path)
            else:
                with open(path, "rb") as handle:
                    state = f"{info.st_mode & 0o111:o} {hashlib.file_digest(handle, 'sha256').hexdigest()}".encode()
        except FileNotFoundError:
            state = b"missing"
        except OSError:
            return None
        found.append(state + b"\t" + name)
    return sorted(found)


class Roux:
    """Answers the same questions as ROUX_IS_VARIANT, ROUX_IS_BOARD_VARIANT, ROUX_RECIPE_HASH and ROUX_STAMP_CURRENT
    in lib/core/common.sh and lib/build/build.sh, for many packages in one process."""

    def __init__(self, env):
        self.root = env["ROUX_ROOT"]
        self.cache = env["ROUX_RECIPE_CACHE"]
        self.arch = env["ROUX_ARCH"]
        self.platform = env.get("ROUX_PLATFORM", "")
        self.arch_conf = env["ROUX_ARCH_CONF"]
        self.platform_conf = env.get("ROUX_PLATFORM_CONF", "")
        self.out = env["ROUX_OUT"]
        self.host_out = env["ROUX_HOST_OUT"]
        self.platform_out = env.get("ROUX_PLATFORM_OUT", "")
        self.board = env.get("ROUX_BOARD", "")
        self.board_out = env.get("ROUX_BOARD_OUT", "")
        self.boards = set(env.get("ROUX_BOARD_NAMES", "").split())
        self.flags = "".join(env[key] + "\n" for key in
                             ("ROUX_OPT_FLAGS", "ROUX_SPEED_FLAGS", "ROUX_LTO_FLAGS", "ROUX_LINK_FLAGS")).encode()
        self.platforms = {name for name in os.listdir(os.path.join(self.root, "device", "platform"))
                          if os.path.isfile(os.path.join(self.root, "device", "platform", name, "platform.conf"))}
        self.recipes, self.variants, self.hashes, self.fresh = {}, {}, {}, {}
        self.board_variants = {}
        self.repos = env.get("ROUX_REPO_ROOT", "")
        self.out_root = env.get("ROUX_OUT_ROOT", "")
        self.sdl = env.get("ROUX_SDL_MAJOR", "")
        self.states, self.keys = {}, {}
        self.again = env.get("ROUX_READ_AGAIN") == "yes" or env.get("ROUX_SKIP_UNCHANGED") == "no"
        self.texts = {}
        self.moves = {}
        try:
            with open(os.path.join(self.root, "packages", "moves.list"), encoding="utf-8") as handle:
                for line in handle:
                    fields = line.rstrip("\n").split("\t")
                    if len(fields) == 5:
                        self.moves.setdefault(fields[0], []).append(fields[1:])
        except FileNotFoundError:
            pass

    def text(self, path):
        if path not in self.texts:
            with open(path, "rb") as handle:
                self.texts[path] = handle.read()
        return self.texts[path]

    def recipe(self, name):
        if name not in self.recipes:
            path = os.path.join(self.cache, name + ".sh")
            if not os.path.exists(path):
                sys.exit(f"No recipe named {name}")
            body = self.text(path)
            fields = {}
            for line in body.decode().splitlines():
                if line.startswith("do_"):
                    break
                key, sep, value = line.partition("=")
                if sep and key in FIELDS:
                    fields[key] = " ".join(shlex.split(value)) if key != "RECIPE" else value
            fields["path"] = path
            fields["body"] = body.split(b"\n", 1)[1] if b"\n" in body else b""
            libretro = "/recipes/libretro/" in fields["RECIPE"] and name.startswith("libretro-")
            base = os.path.join(self.root, "packages/patches", "libretro", name[9:]) if libretro else \
                os.path.join(self.root, "packages/patches", name)
            fields["patches"] = base
            fields["files"] = os.path.join(self.root, "packages/files", "libretro", name[9:]) if libretro else \
                os.path.join(self.root, "packages/files", name)
            self.recipes[name] = fields
        return self.recipes[name]

    def kind(self, name):
        return self.recipe(name).get("KIND") or "target"

    def variant(self, name):
        if not self.platform:
            return False
        if name not in self.variants:
            recipe = self.recipe(name)
            found = recipe.get("PLATFORM_OPTIONS") == "1" or os.path.isdir(os.path.join(recipe["patches"], self.platform))
            if not found and self.kind(name) != "host":
                found = any(self.variant(dep) for dep in recipe.get("DEPENDS", "").split())
            self.variants[name] = found
        return self.variants[name]

    def board_variant(self, name):
        if not self.board:
            return False
        if name not in self.board_variants:
            recipe = self.recipe(name)
            found = recipe.get("BOARD_OPTIONS") == "1" or os.path.isdir(os.path.join(recipe["patches"], self.board)) \
                or os.path.isdir(os.path.join(recipe["files"], self.board))
            if not found and self.kind(name) != "host":
                found = any(self.board_variant(dep) for dep in recipe.get("DEPENDS", "").split())
            self.board_variants[name] = found
        return self.board_variants[name]

    def stamp(self, name):
        if self.kind(name) == "host":
            out = self.host_out
        elif self.board_variant(name):
            out = self.board_out
        elif self.variant(name):
            out = self.platform_out
        else:
            out = self.out
        return os.path.join(out, "stamp", name)

    def settings(self, path, prefix):
        return b"".join(line for line in self.text(path).splitlines(True) if line.startswith(prefix))

    def patch_files(self, recipe):
        dirs = [recipe["patches"], os.path.join(recipe["patches"], self.arch)]
        if self.platform:
            dirs.append(os.path.join(recipe["patches"], self.platform))
        if self.board:
            dirs.append(os.path.join(recipe["patches"], self.board))
        for folder in dirs:
            if not os.path.isdir(folder):
                continue
            with os.scandir(folder) as entries:
                yield from sorted((entry.path for entry in entries
                                   if entry.name.endswith(".patch") and entry.is_file(follow_symlinks=False)),
                                  key=os.fsencode)

    def support_files(self, recipe):
        top = recipe["files"]
        if not os.path.isdir(top) or os.path.islink(top):
            return
        found = []
        for folder, dirs, files in os.walk(top):
            for name in files:
                path = os.path.join(folder, name)
                if os.path.isfile(path) and not os.path.islink(path):
                    found.append(path)
        for path in sorted(found, key=os.fsencode):
            relative = path[len(top) + 1:]
            first = relative.split("/", 1)[0]
            if first != relative and first != self.platform and first in self.platforms:
                continue
            if first != relative and first != self.board and first in self.boards:
                continue
            yield relative, path

    def hash(self, name):
        if name not in self.hashes:
            self.hashes[name] = self.hash_body(name, self.recipe(name)["body"])
        return self.hashes[name]

    def hash_body(self, name, body):
        recipe = self.recipe(name)
        host = self.kind(name) == "host"
        digest = hashlib.sha256()
        if not host:
            digest.update(self.settings(self.arch_conf, b"ROUX_"))
        if recipe.get("STYLE") == "libretro":
            digest.update(self.settings(self.arch_conf, b"LIBRETRO_"))
        board = self.board_variant(name)
        if self.variant(name) or board:
            digest.update(self.settings(self.platform_conf, b"ROUX_"))
        if board:
            digest.update(f"board {self.board}\n".encode())
        if not host:
            digest.update(self.flags)
        digest.update(body)
        for path in self.patch_files(recipe):
            digest.update(self.text(path))
        for relative, path in self.support_files(recipe):
            digest.update(relative.encode() + b"\n")
            digest.update(self.text(path))
        return digest.hexdigest()

    def sources(self, name):
        recipe = self.recipe(name)
        if not recipe.get("REPO") or not recipe.get("READS") or not self.repos:
            return ""
        if name not in self.states:
            digest = hashlib.sha256(f"SDL {self.sdl}\n".encode())
            for place in [recipe["REPO"], *recipe["READS"].split()]:
                output = place.startswith("output/")
                folder = os.path.join(self.out_root, place[7:]) if output else os.path.join(self.repos, place)
                listed = [] if not os.path.isdir(folder) else by_time(folder) if output else by_contents(folder)
                if listed is None:
                    self.states[name] = ""
                    return ""
                digest.update(f"{place} {len(listed)}\n".encode() + b"\n".join(listed) + b"\n")
            self.states[name] = digest.hexdigest()
        return self.states[name]

    def sources_current(self, name):
        if self.again:
            return False
        try:
            with open(self.stamp(name) + ".sources", encoding="utf-8") as handle:
                return handle.read().strip() == self.sources(name) != ""
        except OSError:
            return False

    def shared(self, name):
        if name not in self.keys:
            self.keys[name] = self.shared_key(name)
        return self.keys[name]

    def shared_key(self, name):
        recipe = self.recipe(name)
        words = set(re.findall(r"[A-Z][A-Z0-9_]+", recipe["body"].decode()))
        if not self.platform or self.board or not self.variant(name) or self.kind(name) == "host":
            return ""
        if any(word.startswith(("ROUX_PLATFORM", "ROUX_BOARD")) for word in words) or self.built_against(name):
            return ""
        digest = hashlib.sha256(self.text(self.arch_conf) + self.flags + f"SDL {self.sdl}\n".encode())
        for line in self.text(self.platform_conf).decode().splitlines():
            if line.partition("=")[0] in words:
                digest.update(line.encode() + b"\n")
        digest.update(recipe["body"])
        for path in self.patch_files(recipe):
            digest.update(self.text(path))
        for relative, path in self.support_files(recipe):
            digest.update(relative.encode() + b"\n" + self.text(path))
        if recipe.get("REPO"):
            state = self.sources(name)
            if not state:
                return ""
            digest.update(state.encode())
        for dep in (recipe.get("DEPENDS", "") + " " + recipe.get("HOST_DEPENDS", "") + " " + recipe.get("EXTRA", "")).split():
            dep = dep.split("@", 1)[0]
            if self.variant(dep) and self.kind(dep) != "host":
                state = self.shared(dep)
                if not state:
                    return ""
            else:
                try:
                    state = f"{self.text(self.stamp(dep)).decode().strip()} {os.stat(self.stamp(dep)).st_mtime_ns}"
                except OSError:
                    state = "missing"
            digest.update(f"{dep} {state}\n".encode())
        return digest.hexdigest()

    def built_against(self, name):
        if not hasattr(self, "bodies"):
            self.bodies = b"".join(self.text(entry.path) for entry in os.scandir(self.cache) if entry.name.endswith(".sh"))
        return f"/build/{name}\"".encode() in self.bodies

    def moved(self, name, stamped):
        """A stamp made before the recipe's source moved, to a download with the same files, stays valid."""
        lines = self.recipe(name)["body"].decode().split("\n")
        current = next((line for line in lines if line.startswith("SHA256=")), "")
        for new_sha, *old in self.moves.get(name, []):
            if current.removeprefix("SHA256=").strip("'") != new_sha:
                continue
            replaced = []
            for line in lines:
                key = next((field for field in old if line.startswith(field.split("=", 1)[0] + "=")), None)
                replaced.append(key if key is not None else line)
            if self.hash_body(name, "\n".join(replaced).encode()) == stamped:
                stamp = self.stamp(name)
                info = os.stat(stamp)
                with open(stamp, "w", encoding="utf-8") as handle:
                    handle.write(self.hash(name) + "\n")
                os.utime(stamp, ns=(info.st_atime_ns, info.st_mtime_ns))
                return True
        return False

    def stale_reason(self, name):
        recipe = self.recipe(name)
        if recipe.get("REPO") and (self.again or not recipe.get("READS")):
            return f"builds from the {recipe['REPO']} repository every time"
        stamp = self.stamp(name)
        try:
            with open(stamp, encoding="utf-8") as handle:
                stamped = handle.read().rstrip("\n")
            if stamped != self.hash(name) and not self.moved(name, stamped):
                return "recipe, patches, files or settings changed"
            mine = os.stat(stamp).st_mtime_ns
        except OSError:
            return "never built"
        for dep in (recipe.get("DEPENDS", "") + " " + recipe.get("HOST_DEPENDS", "") + " " + recipe.get("EXTRA", "")).split():
            try:
                if os.stat(self.stamp(dep.split("@", 1)[0])).st_mtime_ns > mine:
                    return f"{dep.split('@', 1)[0]} was built after it"
            except OSError:
                pass
        if recipe.get("REPO") and not self.sources_current(name):
            return f"the {recipe['REPO']} repository or something it reads changed"
        return ""

    def stamp_current(self, name):
        return not self.stale_reason(name)

    def current(self, name, chain=()):
        if name in self.fresh:
            return self.fresh[name]
        if name in chain:
            return False
        recipe = self.recipe(name)
        ok = True
        for dep in (recipe.get("HOST_DEPENDS", "") + " " + recipe.get("DEPENDS", "")).split():
            ok = self.current(dep, chain + (name,)) and ok
        ok = ok and self.stamp_current(name)
        self.fresh[name] = ok
        return ok

    def plan(self, names):
        order, seen = [], set()

        def visit(name, chain):
            if name in seen or name in chain:
                return
            for dep in (self.recipe(name).get("HOST_DEPENDS", "") + " " + self.recipe(name).get("DEPENDS", "")).split():
                visit(dep, chain + (name,))
            seen.add(name)
            if not self.current(name):
                deps = (self.recipe(name).get("HOST_DEPENDS", "") + " " + self.recipe(name).get("DEPENDS", "")).split()
                waiting = next((dep for dep in deps if not self.current(dep)), "")
                reason = self.stale_reason(name) or f"needs {waiting}, which will be built"
                order.append((name, reason))

        for name in names:
            visit(name, ())
        return order

    def durations(self):
        """The last successful build time of each package, keyed as ROUX_HISTORY records it."""
        found = {}
        path = os.path.join(os.path.dirname(self.out), "history.tsv")
        try:
            with open(path, encoding="utf-8") as handle:
                for line in handle:
                    field = line.rstrip("\n").split("\t")
                    if len(field) >= 8 and field[1] == "built" and field[7].isdigit():
                        found[(field[2], field[5], field[6])] = int(field[7])
        except OSError:
            pass
        return found

    def estimate(self, order, slots):
        """Seconds the scheduler would take for the planned packages, and how many were never built."""
        known = self.durations()
        cost, unknown = {}, 0
        for name, _ in order:
            where = "host" if self.kind(name) == "host" else self.arch
            key = (name, where, self.platform if self.variant(name) else "")
            if key in known:
                cost[name] = known[key]
            elif self.kind(name) in ("meta", "source"):
                cost[name] = 0
            else:
                cost[name], unknown = 60, unknown + 1
        planned = [name for name, _ in order]
        finish, free = {}, [0] * max(1, slots)
        for name in planned:
            deps = (self.recipe(name).get("HOST_DEPENDS", "") + " " + self.recipe(name).get("DEPENDS", "")).split()
            ready = max([finish.get(dep, 0) for dep in deps] + [0])
            free.sort()
            start = max(ready, free[0])
            free[0] = finish[name] = start + cost[name]
        return max(finish.values(), default=0), unknown

    def runtime(self, names):
        """Every package these need at run time, dependencies first, leaving out build-only ones."""
        order, seen = [], set()

        def visit(name):
            if name in seen:
                return
            seen.add(name)
            recipe = self.recipe(name)
            if self.kind(name) in ("toolchain", "meta", "host", "source") or recipe.get("BUILD_ONLY", "0") != "0":
                return
            for dep in recipe.get("DEPENDS", "").split():
                visit(dep)
            order.append(name)

        for name in names:
            visit(name)
        return order

    def optional(self, name):
        try:
            path = " ".join(shlex.split(self.recipe(name)["RECIPE"])).replace("$ROUX_ROOT", self.root)
            with open(path, encoding="utf-8") as handle:
                for line in handle:
                    key, sep, value = line.partition("=")
                    if sep and key.strip() == "optional":
                        return set(value.split())
                    if line.startswith("["):
                        break
        except OSError:
            pass
        return set()

    def missing(self, names):
        wanted = set(names)
        found = set()
        for name in names:
            if "/recipes/toolchain/" in self.recipe(name)["RECIPE"]:
                continue
            optional = self.optional(name)
            for dep in self.recipe(name).get("DEPENDS", "").split():
                if dep in optional:
                    continue
                if self.kind(dep) in ("toolchain", "meta", "host") or self.recipe(dep).get("BUILD_ONLY", "0") != "0":
                    continue
                if dep not in wanted:
                    found.add(f"{dep} (for {name})")
        return sorted(found)


def main():
    if len(sys.argv) < 2 or sys.argv[1] not in ("mark", "check-set", "plan", "runtime", "board", "hash", "stamp", "moved", "inputs", "unchanged"):
        sys.exit("Usage: fresh.py mark|check-set|plan|runtime|board|hash|stamp|moved|inputs|unchanged NAME...")
    roux = Roux(os.environ)
    command, names = sys.argv[1], sys.argv[2:]
    if command == "mark":
        session = os.environ["ROUX_SESSION"]
        for name in names:
            roux.current(name)
        ready = 0
        for name, ok in roux.fresh.items():
            if ok:
                open(os.path.join(session, name), "w").close()
            if ok or os.path.exists(os.path.join(session, name)):
                ready += 1
        total = len(roux.fresh)
        print(f">>> Build check: {total} packages checked, {ready} already ready, {total - ready} pending")
    elif command == "check-set":
        for line in roux.missing(names):
            print(line)
    elif command == "plan":
        summary = names[:1] == ["--summary"]
        order = roux.plan(names[1:] if summary else names)
        if not summary:
            width = max((len(name) for name, _ in order), default=0)
            for name, reason in order:
                print(f"{name:<{width}}  {reason}")
        if not order:
            print("Everything is current")
        else:
            seconds, unknown = roux.estimate(order, int(os.environ.get("ROUX_PARALLEL") or 4))
            minutes = max(1, round(seconds / 60))
            note = f", {unknown} never built before" if unknown else ""
            print(f"{len(order)} to build, about {minutes} min{note}")
    elif command == "runtime":
        print("\n".join(roux.runtime(names)))
    elif command == "board":
        print("\n".join(name for name in roux.runtime(names) if roux.board_variant(name)))
    elif command == "hash":
        for name in names:
            print(name, roux.hash(name))
    elif command == "inputs":
        for name in names:
            print(roux.sources(name) or "-", roux.shared(name) or "-")
    elif command == "unchanged":
        if not all(roux.sources_current(name) for name in names):
            sys.exit(1)
    elif command == "moved":
        for name in names:
            stamp = roux.stamp(name)
            try:
                with open(stamp, encoding="utf-8") as handle:
                    stamped = handle.read().rstrip("\n")
            except OSError:
                sys.exit(1)
            if stamped != roux.hash(name) and not roux.moved(name, stamped):
                sys.exit(1)
    else:
        for name in names:
            print(name, roux.stamp(name))


main()
