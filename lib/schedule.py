import os
import shlex
import subprocess
import sys
import time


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


def main():
    cache, slots, command = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
    separator = command.index("--")
    targets, command = command[separator + 1:], command[:separator]
    graph = closure(cache, targets)

    session = os.environ.get("ROUX_SESSION", "")
    jobs = int(os.environ["ROUX_JOBS"])
    done = {name for name in graph if session and os.path.exists(os.path.join(session, name))}
    running, failed = {}, []
    while len(done) < len(graph):
        if not failed:
            ready = sorted(name for name, needs in graph.items()
                           if name not in done and name not in running and all(need in done for need in needs))
            free = jobs - sum(count for _, count in running.values())
            batch = ready[:min(slots - len(running), free)]
            for index, name in enumerate(batch):
                count = free // (len(batch) - index)
                env = dict(os.environ, ROUX_WORKER_JOBS=str(count))
                running[name] = subprocess.Popen(command + [name], env=env), count
                free -= count
        if not running:
            break
        time.sleep(0.05)
        for name, (process, _) in list(running.items()):
            code = process.poll()
            if code is None:
                continue
            del running[name]
            if code == 0:
                done.add(name)
            else:
                failed.append(name)

    if failed:
        sys.exit(f"Failed: {' '.join(failed)}")
    missing = set(graph) - done
    if missing:
        sys.exit(f"Not built because of a dependency loop: {' '.join(sorted(missing))}")


main()
