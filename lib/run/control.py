"""Watch the Roux that is already running, or stop it and clear up what it left unfinished."""
import fcntl
import glob
import os
import shutil
import signal
import sys
import time

# Isolated Python mode excludes the local module directory.
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from instance import building, length, packages, processes, read, report, started

SOFT, HARD, NONE = 8, 15, 3
LEFTOVERS = {
    "output": ("*/.session.*", "*/platform/*/.lib32.*", "*/rootfs/*.stage.*", "*/platform/*/rootfs/*.stage.*",
               "*/platform/*/board/*/rootfs/*.stage.*", "*/packages/.stage.*", "*/platform/*/packages/.stage.*",
               "*/platform/*/lib32.sqfs.new", "*/log/*.ccache", "*/platform/*/log/*.ccache",
               "*/platform/*/board/*/log/*.ccache", "*/platform/*/pkg/*.copy"),
    "workspace": (".images.*", "device/.image.*", "device/*/.image.*", "compress/.image.*", "compress/*/.image.*",
                  "compress/*/.digest.*", "compress/*/.hash.*", "compress/*/.checksums.*", "rootfs/.rootfs.*", "update/.stage-*", "user/*.new", "emulation/*/*.new.*",
                  "vm/root.new", "vm/next", "shared/areas/*.new", "shared/layers/*.new", "shared/userdata/.new", "shared/blocks/.new.*", "shared/blocks/places/.new.*"),
    "root": ("device/*/base.work",),
    "sources": (".download.*", ".git.*"),
}


def running(root):
    values = read(os.path.join(root, ".state/running"))
    return values if values.get("pid") and values.get("start") and started(values["pid"]) == values["start"] else None


def text_of(pid, name):
    try:
        with open(f"/proc/{pid}/{name}", "rb") as handle:
            return handle.read()
    except OSError:
        return b""


def tree(pid):
    table, found = processes(), {pid}
    while True:
        more = {child for child, (parent, _) in table.items() if parent in found} - found
        if not more:
            return found
        found |= more


def ancestors():
    table, found, one = processes(), set(), os.getpid()
    while one in table:
        found.add(one)
        one = table[one][0]
    return found


def members(pid):
    """Everything the run started, except QEMU windows it leaves open and the guard, which clears up after it."""
    found = tree(pid)
    for line in text_of(pid, "cgroup").decode(errors="replace").splitlines():
        if line.startswith("0::") and os.path.basename(line).startswith("roux-"):
            try:
                with open("/sys/fs/cgroup" + line[3:] + "/cgroup.procs", encoding="utf-8") as handle:
                    found |= {int(one) for one in handle.read().split()}
            except OSError:
                pass
    left = {one for one in found if b"\0ROUX_KEEP=1\0" in b"\0" + text_of(one, "environ")}
    guard = {one for one in found if b"lib/run/guard.py\0" in text_of(one, "cmdline")}
    return found - left - guard - {os.getpid()}, bool(left)


def action(root):
    values = read(os.path.join(root, ".state/action"))
    return values if values.get("pid") and started(values["pid"]) == values.get("start") else None


def view(root):
    values = running(root)
    if not values:
        return NONE
    state = os.path.join(root, ".state")
    current = action(root)
    if not values.get("command") and not current:
        print("Its menu is open, and it is not building anything at the moment.")
        return 2
    title = f"./roux {values['command']}" if values.get("command") else current.get("title", "Roux")
    source = current or {"log": os.path.join(state, "log"), "pid": values["pid"], "since": values["time"]}
    if not os.path.isfile(source["log"]):
        print("This run started before Roux kept a log to watch.")
        return 2
    print("\n".join((title, source["log"], source["pid"], source["since"], values.get("output", ""))))
    return 0


def ask(root):
    values = running(root)
    if not values:
        return NONE
    what = f"./roux {values['command']}" if values.get("command") else "The Roux menu"
    lines = [f"{what} has been running for {length(time.time() - float(values['time']))}."]
    doing = packages(values["output"]) if values.get("output") else []
    if doing:
        lines.append("Being built now, and started again next time: " + ", ".join(one.split(",")[0] for one in doing) + ".")
    lines.append("Packages and images already finished are kept.")
    if not values.get("command"):
        lines.append(f"Its menu closes too{', in ' + values['terminal'] if values.get('terminal') else ''}.")
    if any(b"image/flash.py\0write" in text_of(one, "cmdline") for one in members(int(values["pid"]))[0]):
        lines.append("It is writing a card, which will not work until it is flashed again.")
    print("\n\n".join(lines + ["Stop it?"]))
    return 0


def send(found, code):
    refused = False
    for pid, start in found.items():
        if started(pid) == start:
            try:
                os.kill(pid, code)
                if code == signal.SIGTERM:
                    os.kill(pid, signal.SIGCONT)
            except PermissionError:
                refused = True
            except OSError:
                pass
    return refused


def remove(path):
    if os.path.islink(path) or not os.path.isdir(path):
        try:
            os.remove(path)
        except OSError:
            return 0
        return 1
    for folder, inner, _ in os.walk(path):
        for one in [folder, *(os.path.join(folder, name) for name in inner)]:
            try:
                if not os.path.islink(one):
                    os.chmod(one, os.stat(one).st_mode | 0o700)
            except OSError:
                pass
    shutil.rmtree(path, ignore_errors=True)
    return 0 if os.path.exists(path) else 1


def unfinished(root):
    found = {}
    try:
        with open(os.path.join(root, ".state/building"), encoding="utf-8") as handle:
            for line in handle:
                what, _, one = line.rstrip("\n").partition("\t")
                if what == "began":
                    found[one] = tuple(one.split("\t"))
                else:
                    found.pop(one, None)
    except OSError:
        pass
    return [one for one in found.values() if len(one) == 2]


def from_repository(kind_out, name):
    for up in (kind_out, os.path.dirname(os.path.dirname(kind_out)), os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(kind_out))))):
        for path in glob.glob(os.path.join(up, ".recipes", "*", name + ".sh")):
            with open(path, encoding="utf-8", errors="replace") as handle:
                return any(line.startswith("REPO=") and line.strip() not in ("REPO=", "REPO=''") for line in handle)
    return False


def clear(values, doing, keep_temp, since=0):
    count, session = 0, os.environ.get("ROUX_SESSION")
    for key, patterns in LEFTOVERS.items():
        if values.get(key):
            for pattern in patterns:
                count += sum(remove(path) for path in glob.glob(os.path.join(glob.escape(values[key]), pattern)) if path != session)
    for name, kind_out in doing:
        path = os.path.join(kind_out, "build", name)
        if os.path.isdir(path) and not from_repository(kind_out, name):
            count += remove(path)
    # A temporary folder outside the workspace may hold other programs' files.
    temp, workspace = values.get("temp"), values.get("workspace")
    if temp and workspace and not keep_temp and os.path.realpath(temp).startswith(os.path.realpath(workspace) + "/") and os.path.isdir(temp):
        count += sum(remove(entry.path) for entry in os.scandir(temp) if entry.name != "ccache"
                     and not (since and (entry.name.startswith("roux-menu.") or entry.stat(follow_symlinks=False).st_ctime < since)))
    return count


def end(find):
    seen, left_open, refused, began = {}, False, False, time.monotonic()
    while time.monotonic() - began < HARD:
        alive, kept = find()
        left_open = left_open or kept
        seen.update({one: started(one) for one in alive if one not in seen})
        seen = {one: start for one, start in seen.items() if start and started(one) == start}
        if not seen:
            break
        refused = send(seen, signal.SIGTERM if time.monotonic() - began < SOFT else signal.SIGKILL)
        time.sleep(0.5)
    return seen, left_open, refused


def removed(count):
    return f"removed {count} unfinished {'file or folder' if count == 1 else 'files and folders'}"


def interrupted(root, pid=None):
    values, own = running(root), ancestors()
    if not values or int(values["pid"]) not in own:
        return NONE
    if pid:
        current = read(os.path.join(root, ".state/action"))
        since = float(current["since"] if current.get("pid") == pid and current.get("since") else time.time())
        end(lambda: (tree(int(pid)) - own if started(pid) else set(), False))
        clear(dict(values, root=root), unfinished(root), False, since)
    else:
        seen, left_open, _ = end(lambda: tuple(one - own if isinstance(one, set) else one for one in members(int(values["pid"]))))
        count = clear(dict(values, root=root), unfinished(root), left_open or bool(seen))
        print(f"Stopped{f', and {removed(count)}' if count else ''}. Finished packages and images are kept.")
    remove(os.path.join(root, ".state/building"))
    return 0


def stop(root):
    values = running(root)
    if not values:
        print("No other Roux is running.")
        return 0
    if os.getuid() not in (0, int(values["user"])):
        print("Another user started it, so only they or an administrator can stop it.")
        return 1
    pid, state = int(values["pid"]), os.path.join(root, ".state")
    doing = building(values["output"]) if values.get("output") else []
    seen, keep_temp, refused = end(lambda: members(pid) if started(pid) == values["start"] else (set(), False))
    if seen:
        print(f"Could not stop {len(seen)} of its programs{', which run as an administrator' if refused else ''}: process {', '.join(map(str, seen))}.")
        return 1
    with open(os.path.join(state, "guard"), "a", encoding="utf-8") as guard:
        until = time.monotonic() + SOFT
        while time.monotonic() < until:
            try:
                fcntl.flock(guard, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except OSError:
                time.sleep(0.2)
    with open(os.path.join(state, "lock"), "a", encoding="utf-8") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if running(root):
            print("Stopped it, but another Roux has started since, so nothing was cleaned up.")
            return 0
        count = clear(dict(values, root=root), doing, keep_temp)
        for name in ("running", "paused", "action", "building"):
            remove(os.path.join(state, name))
    print(f"Stopped, and {removed(count)}. Finished packages and images are kept.")
    return 0


def main():
    command, root, *rest = sys.argv[1:]
    if command == "status":
        values = running(root)
        if not values:
            return NONE
        report(values, root)
        return 0
    return {"view": view, "ask": ask, "stop": stop, "interrupted": interrupted}[command](root, *rest)


if __name__ == "__main__":
    sys.exit(main())
