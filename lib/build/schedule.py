import os
import shlex
import sys
import time

from board import Board
from memory import available_mib, job_limit, memory_problem, reserve_mib, wait_until_clear
from pool import Pool, supported

PAUSED = os.path.join(os.environ.get("ROUX_ROOT", ""), ".state/paused")


def recipe_fields(cache, name):
    path = os.path.join(cache, name + ".sh")
    if not os.path.exists(path):
        sys.exit(f"No recipe named {name}")
    fields = {}
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            if "=" not in line or line.startswith((" ", "\t")):
                continue
            key, value = line.rstrip("\n").split("=", 1)
            if key in ("DEPENDS", "HOST_DEPENDS"):
                fields[key] = shlex.split(value)[0].split() if value else []
    return fields.get("DEPENDS", []) + fields.get("HOST_DEPENDS", [])


def closure(cache, targets):
    graph = {}
    pending = list(targets)
    while pending:
        name = pending.pop()
        if name in graph:
            continue
        graph[name] = recipe_fields(cache, name)
        pending.extend(graph[name])
    return graph


def usual_times():
    found = {}
    try:
        with open(os.path.join(os.environ.get("ROUX_OUT_ROOT", ""), "history.tsv"), encoding="utf-8") as handle:
            for line in handle:
                field = line.rstrip("\n").split("\t")
                if len(field) > 7 and field[1] == "built" and field[7].isdigit():
                    found[field[2]] = int(field[7])
    except OSError:
        pass
    return found


def blocked_by(graph, failed):
    """Packages that cannot be built because something they need failed."""
    blocked, grew = set(), bool(failed)
    while grew:
        grew = False
        for name, needs in graph.items():
            if name not in blocked and name not in failed and any(need in blocked or need in failed for need in needs):
                blocked.add(name)
                grew = True
    return blocked


def urgency(graph, usual):
    """How long each package and everything waiting on it usually takes, so the ones that hold up most start first."""
    waiting = {name: [] for name in graph}
    for name, needs in graph.items():
        for need in needs:
            waiting[need].append(name)
    found = {}

    def measure(name, above=()):
        if name in above:
            return 0
        if name not in found:
            found[name] = usual.get(name, 60) + max((measure(other, (*above, name)) for other in waiting[name]), default=0)
        return found[name]

    for name in graph:
        measure(name)
    return found


def progress(board, graph, done, running, slots, total, usual, pace):
    left = {name: usual.get(name, 60) for name in graph if name not in done}
    for name, (_, _, began) in running.items():
        spent = (time.monotonic() - began) / pace
        left[name] = max(5, left[name] - spent if spent < left[name] else spent / 4)
    chains = {}

    def chain(name):
        if name not in chains:
            chains[name] = 0
            chains[name] = left[name] + max((chain(need) for need in graph[name] if need in left), default=0)
        return chains[name]

    seconds = max(sum(left.values()) / slots, max((chain(name) for name in left), default=0)) * pace
    minutes = max(1, round(seconds / 60))
    when = f"{minutes // 60} h {minutes % 60} min" if minutes >= 60 else f"{minutes} min"
    line = f">>> Progress: {total - len(left)} of {total} packages, about {when} left"
    board.say(line)
    if os.environ.get("ROUX_INSTANCE"):
        try:
            with open(os.path.join(os.environ["ROUX_ROOT"], ".state/log"), "a", encoding="utf-8") as handle:
                handle.write(line + "\n")
        except (OSError, KeyError):
            pass


def main():
    cache, slots, command = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
    separator = command.index("--")
    targets, command = command[separator + 1:], command[:separator]
    graph = closure(cache, targets)

    session = os.environ.get("ROUX_SESSION", "")
    jobs = int(os.environ["ROUX_JOBS"])
    done = {name for name in graph if session and os.path.exists(os.path.join(session, name))}
    running, failed, blocked = {}, [], set()
    durations, longest, predecessor = {}, {}, {}
    total, usual, spent, expected = len(graph) - len(done), usual_times(), 0, 0
    urgent = urgency(graph, usual)
    pool = Pool(jobs) if total and not os.environ.get("ROUX_JOB_POOL") and supported() else None
    board = Board()
    while len(done) < len(graph):
        if pool and not running:
            pool.refill()
        ready = sorted((name for name, needs in graph.items()
                       if name not in done and name not in running and name not in failed and all(need in done for need in needs)),
                       key=lambda name: (-urgent[name], name))
        free = slots - len(running) if pool else jobs - sum(count for _, count, _ in running.values())
        if ready and free and len(running) < slots:
            if not running:
                wait_until_clear(memory_problem)
            available = available_mib()
            if running and (available < reserve_mib() or os.path.exists(PAUSED)):
                free = 0
            else:
                free = job_limit(available, free)
        batch = ready[:min(slots - len(running), free)]
        for index, name in enumerate(batch):
            count = free // (len(batch) - index)
            env = dict(os.environ, ROUX_WORKER_JOBS=str(count))
            if pool:
                # Programs that cannot share the pool get an even part of it.
                env.update(ROUX_WORKER_JOBS=str(max(1, jobs // (len(running) + len(batch) - index))), ROUX_JOB_POOL=pool.path)
            else:
                env.pop("ROUX_JOB_POOL", None)
            running[name] = board.start(name, command + [name], env), count, time.monotonic()
            free -= count
            if pool:
                pool.started()
        if not running:
            break
        if total > 1:
            progress(board, graph, done | blocked | set(failed), running, slots, total, usual, min(3, max(0.3, (spent + 60) / (expected + 60))))
        # Readiness cannot change until a worker exits or a pause ends.
        held = os.path.exists(PAUSED)
        while all(process.poll() is None for process, _, _ in running.values()):
            time.sleep(0.05)
            if pool:
                pool.balance()
            if held and not os.path.exists(PAUSED):
                break
        for name, (process, _, started) in list(running.items()):
            code = process.poll()
            if code is None:
                continue
            del running[name]
            board.finish(name)
            if pool:
                pool.finished()
            if code == 0:
                done.add(name)
                durations[name] = time.monotonic() - started
                if name in usual:
                    spent += durations[name]
                    expected += usual[name]
                parent = max((dep for dep in graph[name] if dep in longest), key=longest.get, default=None)
                predecessor[name] = parent
                longest[name] = durations[name] + longest.get(parent, 0)
            else:
                failed.append(name)
                blocked = blocked_by(graph, failed)

    board.close()
    if pool:
        pool.close()
    if longest:
        end = max(longest, key=longest.get)
        chain, step = [], end
        while step is not None:
            chain.append(f"{step} ({durations[step]:.1f}s)")
            step = predecessor[step]
        print(f"Longest completed dependency chain ({longest[end]:.1f}s): " + " -> ".join(reversed(chain)), flush=True)

    if failed:
        if blocked:
            print(f"Not built, because they need a package that failed: {' '.join(sorted(blocked))}", file=sys.stderr)
        sys.exit(f"Failed: {' '.join(failed)}")
    missing = set(graph) - done
    if missing:
        sys.exit(f"Not built because of a dependency loop: {' '.join(sorted(missing))}")


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(130)
