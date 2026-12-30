import fcntl
import glob
import os
import pwd
import re
import sys
import time

PHASE = re.compile(rb"^(?:\d\d:\d\d:\d\d  )?>>> Phase: \S+ \| (.+)$", re.M)


def started(pid):
    try:
        with open(f"/proc/{pid}/stat", encoding="utf-8", errors="replace") as handle:
            fields = handle.read().rpartition(")")[2].split()
    except OSError:
        return ""
    return "" if fields[0] == "Z" else fields[19]


def read(path):
    values = {}
    try:
        with open(path, encoding="utf-8") as handle:
            for line in handle:
                key, _, value = line.rstrip("\n").partition("=")
                values[key] = value
    except OSError:
        pass
    return values


def processes():
    found = {}
    for name in os.listdir("/proc"):
        if name.isdigit():
            try:
                with open(f"/proc/{name}/stat", encoding="utf-8", errors="replace") as handle:
                    fields = handle.read().rpartition(")")[2].split()
                found[int(name)] = (int(fields[1]), int(fields[21]) * os.sysconf("SC_PAGE_SIZE"))
            except OSError:
                pass
    return found


def family(pid):
    table, wanted = processes(), {pid}
    grew = True
    while grew:
        more = {child for child, (parent, _) in table.items() if parent in wanted} - wanted
        grew = bool(more)
        wanted |= more
    return len(wanted), sum(table[one][1] for one in wanted if one in table)


def building(output):
    held = set()
    try:
        with open("/proc/locks", encoding="utf-8") as handle:
            for line in handle:
                if "->" not in line:
                    held.add(line.split()[5].rpartition(":")[2])
    except OSError:
        return []
    found = []
    for pattern in ("*/stamp/*.lock", "*/platform/*/stamp/*.lock", "*/platform/*/board/*/stamp/*.lock"):
        for path in glob.glob(os.path.join(output, pattern)):
            try:
                if str(os.stat(path).st_ino) not in held:
                    continue
            except OSError:
                continue
            found.append((os.path.basename(path)[:-5], os.path.dirname(os.path.dirname(path))))
    return found


def packages(output):
    found = []
    for name, kind_out in building(output):
        phase = ""
        try:
            with open(os.path.join(kind_out, "log", name + ".log"), "rb") as handle:
                phases = PHASE.findall(handle.read())
            phase = phases[-1].decode(errors="replace").lower() if phases else ""
        except OSError:
            pass
        found.append(f"{name}, {phase}" if phase else name)
    return found


def latest(root):
    found = ""
    try:
        with open(os.path.join(root, ".state/log"), encoding="utf-8", errors="replace") as handle:
            for line in handle:
                if line.startswith(">>> ") and not line.startswith((">>> Progress: ", ">>> Phase: ", ">>> Package log: ")):
                    found = line[4:].strip()
    except OSError:
        pass
    return found


def length(seconds):
    hours, minutes = divmod(int(seconds) // 60, 60)
    if hours:
        return f"{hours} h {minutes} min"
    return f"{minutes} min" if minutes else "less than a minute"


def report(values, root):
    pid = int(values["pid"])
    try:
        user = pwd.getpwuid(int(values["user"])).pw_name
    except (KeyError, ValueError):
        user = values.get("user", "")
    began = float(values["time"])
    count, memory = family(pid)
    doing = packages(values["output"]) if values.get("output") else []
    rows = [("Command", "./roux " + values["command"] if values["command"] else "./roux, with the menu open"),
            ("Running for", f"{length(time.time() - began)}, since {time.strftime('%H:%M on %d %B', time.localtime(began))}"),
            ("User", user), ("Process ID", str(pid)), ("Terminal", values.get("terminal") or "none, it runs in the background")]
    if doing:
        rows.append(("Building", doing[0]))
        rows += [("", one) for one in doing[1:6]]
        if len(doing) > 6:
            rows.append(("", f"and {len(doing) - 6} more"))
    elif latest(root):
        rows.append(("Doing", latest(root)))
    try:
        with open(os.path.join(root, ".state/paused"), encoding="utf-8") as handle:
            rows.append(("Paused", handle.read().strip()))
    except OSError:
        pass
    rows.append(("Using", f"{count} processes, {memory / 2**30:.1f} GiB of memory"))
    if values.get("workspace"):
        rows.append(("Workspace", values["workspace"]))
    print("\n".join(f"{name:<12} {value}" for name, value in rows))


def terminal():
    for number in (0, 1, 2):
        try:
            return os.ttyname(number)
        except OSError:
            pass
    return ""


def main():
    root, pid, *command = sys.argv[1:]
    state = os.path.join(root, ".state")
    os.makedirs(state, exist_ok=True)
    path = os.path.join(state, "running")
    with open(os.path.join(state, "lock"), "a", encoding="utf-8") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        values = read(path)
        if values.get("pid") and values["pid"] != pid and started(values["pid"]) == values.get("start"):
            if os.environ.get("ROUX_INSTANCE") == values["pid"]:
                return 0
            report(values, root)
            return 1
        with open(path + ".new", "w", encoding="utf-8") as handle:
            handle.write(f"pid={pid}\nstart={started(pid)}\nuser={os.getuid()}\ntime={time.time()}\nterminal={terminal()}\n"
                         f"command={' '.join(command)}\n")
        os.replace(path + ".new", path)
        for name in ("log", "building"):
            with open(os.path.join(state, name), "w", encoding="utf-8"):
                pass
    return 2


if __name__ == "__main__":
    sys.exit(main())
