"""Estimate build capacity from free host RAM and enclosing cgroup v2 limits."""
from pathlib import Path
import sys

MIB = 1024 * 1024


def available_mib():
    available = next(int(line.split()[1]) * 1024 for line in Path("/proc/meminfo").read_text().splitlines()
                     if line.startswith("MemAvailable:"))
    root = Path("/sys/fs/cgroup")
    for line in Path("/proc/self/cgroup").read_text().splitlines():
        if not line.startswith("0::"):
            continue
        group = root / line[3:].lstrip("/")
        # A container can expose just the root of its delegated hierarchy.
        if not group.is_dir() or ".." in group.parts:
            group = root
        while True:
            try:
                limit = (group / "memory.max").read_text().strip()
                if limit != "max":
                    used = int((group / "memory.current").read_text())
                    available = min(available, max(0, int(limit) - used))
            except FileNotFoundError:
                pass
            if group == root:
                break
            group = group.parent
    return available // MIB


def job_limit(available, requested):
    return max(1, min(requested, (available - 1024) // 1536))


if __name__ == "__main__":
    available = available_mib()
    if len(sys.argv) > 2 and sys.argv[2] == "build" and available < 1024:
        sys.exit(f"Only {available} MiB of RAM available. Free memory before starting another package.")
    print(job_limit(available, int(sys.argv[1])))
