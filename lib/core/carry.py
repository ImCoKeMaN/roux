import fnmatch
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

KEPT_COPIES = 10
SETTINGS = "config/settings.conf"
LOCAL = "config/local.conf"
COOKBOOKS = "packages/cookbooks/*.list"
VALUE = re.compile(rb"^([A-Z][A-Z0-9_]*)=(.*)$")


def git(root, *words, check=True):
    done = subprocess.run(["git", "-C", root, *words], capture_output=True, check=False)
    if check and done.returncode:
        raise OSError(done.stderr.decode("utf-8", "replace").strip())
    return done


def names(root, *words):
    return {os.fsdecode(name) for name in git(root, *words).stdout.split(b"\0") if name}


def read(path):
    with open(path, "rb") as handle:
        return handle.read()


def stage(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".new", "wb") as handle:
        handle.write(data)
        handle.flush()
        os.fsync(handle.fileno())
    if os.path.exists(path):
        shutil.copymode(path, path + ".new")


def write(path, data):
    stage(path, data)
    os.replace(path + ".new", path)


def merged(root, keep, mine, base, theirs):
    with tempfile.TemporaryDirectory(dir=keep, prefix=".merge.") as work:
        paths = [os.path.join(work, name) for name in ("mine", "base", "theirs")]
        for path, data in zip(paths, (mine, base, theirs)):
            write(path, data)
        done = git(root, "merge-file", "-p", "-q", *paths, check=False)
    return done.stdout if done.returncode == 0 else None


def own_values(mine, base):
    def split(data):
        lines = [line.rstrip() for line in data.splitlines()]
        found = [VALUE.match(line) for line in lines]
        return [match.group(1) if match else line for match, line in zip(found, lines)], {match.group(1): match.group(2) for match in found if match}

    (shape, values), (shipped, defaults) = split(mine), split(base)
    return {key: value for key, value in values.items() if value and value != defaults[key]} if shape == shipped else None


def add_local(root, values):
    path = os.path.join(root, LOCAL)
    text = read(path) if os.path.exists(path) else b""
    have = {match.group(1) for match in map(VALUE.match, text.splitlines()) if match and match.group(2)}
    added = [key for key in values if key not in have]
    if added:
        write(path, text + (b"\n" if text and not text.endswith(b"\n") else b"") + b"".join(key + b"=" + values[key] + b"\n" for key in added))
    return [key.decode() for key in added]


def drop_staged(paths):
    for path in paths:
        if os.path.exists(path + ".new"):
            os.unlink(path + ".new")


def main():
    root, keep = sys.argv[1:]
    incoming = names(root, "diff", "-z", "--name-only", "--no-renames", "HEAD", "@{u}")
    changed = names(root, "diff", "-z", "--name-only", "--no-renames", "HEAD") & incoming
    changed = sorted(name for name in changed if os.path.lexists(os.path.join(root, name)))
    os.makedirs(keep, exist_ok=True)

    after, mine, values, blocked, apart = {}, {}, {}, [], set()
    for name in changed:
        path = os.path.join(root, name)
        theirs = git(root, "show", "@{u}:" + name, check=False)
        base = git(root, "show", "HEAD:" + name, check=False)
        if os.path.islink(path) or not os.path.isfile(path) or theirs.returncode or base.returncode:
            blocked.append(name)
            continue
        mine[name] = read(path)
        if mine[name] in (theirs.stdout, base.stdout):
            continue
        if name != SETTINGS and not fnmatch.fnmatch(name, COOKBOOKS):
            blocked.append(name)
            continue
        result = merged(root, keep, mine[name], base.stdout, theirs.stdout)
        if result is None and name == SETTINGS:
            values = own_values(mine[name], base.stdout) or {}
            if not values:
                blocked.append(name)
            continue
        if result is None:
            result = mine[name]
            apart.add(name)
        after[name] = result
    if blocked:
        print("\n".join("\t" + name for name in blocked))
        return 1

    for each in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(each, signal.SIG_IGN)
    head = git(root, "rev-parse", "--short", "HEAD").stdout.decode().strip()
    folder = os.path.join(keep, time.strftime("%Y%m%d-%H%M%S-") + head)
    local = os.path.join(root, LOCAL)
    staged = [os.path.join(root, name) for name in after]
    try:
        for name, data in {**mine, **({LOCAL: read(local)} if os.path.exists(local) else {})}.items():
            write(os.path.join(folder, name), data)
        for name, data in after.items():
            stage(os.path.join(root, name), data)
        added = add_local(root, values) if values else []
    except OSError:
        drop_staged(staged)
        shutil.rmtree(folder, ignore_errors=True)
        raise
    try:
        if mine:
            git(root, "checkout", "HEAD", "--", *mine)
        git(root, "merge", "--ff-only", "--quiet", "@{u}")
    except OSError as error:
        for name, data in mine.items():
            write(os.path.join(root, name), data)
        drop_staged(staged)
        print(error, file=sys.stderr)
        return 1
    for name, data in after.items():
        path = os.path.join(root, name)
        changes = data != read(path)
        os.replace(path + ".new", path)
        if name in apart:
            print(f"Kept your own {name} as it was. The update changed it too, and this shows the difference:\n  git -C {root} diff -- {name}")
        elif changes:
            print(f"Kept your changes to {name}")
    if values:
        print(f"Moved your values in {SETTINGS} to {LOCAL}{': ' + ' '.join(added) if added else ''}")
    for old in sorted(name for name in os.listdir(keep) if re.match(r"\d{8}-\d{6}-", name))[:-KEPT_COPIES]:
        shutil.rmtree(os.path.join(keep, old))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except OSError as problem:
        sys.exit(str(problem))
