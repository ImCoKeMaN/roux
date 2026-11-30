"""Relocate machine-local configuration before Roux initialises its build paths."""

import os
from pathlib import Path
import re
import shlex
import stat
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
MARKER = ROOT / "config/local/.roux-root"
PATH_KEYS = {"ROUX_SOURCES", "ROUX_OUT_ROOT", "ROUX_WORKSPACE", "ROUX_REPO_ROOT",
             "MUOS_REPO_ROOT", "MUOS_TOOLCHAIN_ROOT"}


def previous_root():
    if MARKER.exists():
        return Path(MARKER.read_text().rstrip("\n"))
    # Builds made before the location marker still record their compiler path.
    for cross in sorted((ROOT / "output").glob("*/cross.cmake")):
        suffix = f"/output/{cross.parent.name}/toolchain/bin/"
        for line in cross.read_text().splitlines():
            if line.startswith("set(CMAKE_C_COMPILER /") and suffix in line:
                return Path(line.split(" ", 1)[1].split(suffix, 1)[0])
    if not any((ROOT / name).exists() for name in ("config/local.conf", "config/local/builder.conf", "config/local/settings.conf")):
        return ROOT
    raise ValueError("Pass the previous builder directory: ./roux relocate PREV_DIR")


def rewrite_config(file, old):
    if not file.exists():
        return
    original = file.read_text()
    lines = original.splitlines(keepends=True)
    for i, line in enumerate(lines):
        m = re.fullmatch(
            r"""([ \t]*(?:export[ \t]+)?(\w+)=)((?:'[^']*'|"(?:\\.|[^"\\])*"|\\.|[^\s'"\\#])+)([ \t]*(?:#.*)?\n?)""",
            line,
        )
        if not m or m[2] not in PATH_KEYS or any(c in m[3] for c in "$`"):
            continue
        words = shlex.split(m[3])
        if len(words) != 1 or not words[0].startswith("/"):
            continue
        path = Path(words[0])
        if path.is_relative_to(old):
            new = ROOT / path.relative_to(old)
        elif (old.parent != Path("/") and path.is_relative_to(old.parent)
              and m[2] in {"MUOS_REPO_ROOT", "ROUX_REPO_ROOT", "MUOS_TOOLCHAIN_ROOT"}):
            # Sibling repositories may have moved together, or Roux alone may have moved.
            new = ROOT.parent / path.relative_to(old.parent)
            if path == old.parent:
                if (path / "frontend").is_dir() or not (new / "frontend").is_dir():
                    continue
            elif not new.exists() or path.exists():
                continue
        else:
            continue
        if new != path:
            quoted = "'" + str(new).replace("'", "'\\''") + "'"
            lines[i] = m[1] + quoted + m[4]
    updated = "".join(lines)
    if original != updated:
        with tempfile.NamedTemporaryFile("w", dir=file.parent, delete=False) as temp:
            temp.write(updated)
            os.fchmod(temp.fileno(), stat.S_IMODE(file.stat().st_mode))
        os.replace(temp.name, file)
        print(f"Updated {file.relative_to(ROOT)}")


def relocate():
    old = Path(sys.argv[1]) if len(sys.argv) == 2 else previous_root()
    if not old.is_absolute() or old == Path("/"):
        raise ValueError("The previous builder directory must be an absolute path below /")
    if MARKER.exists() and previous_root() == ROOT:
        print(f"Roux is already configured for {ROOT}")
        return
    if old != ROOT:
        for name in ("config/local.conf", "config/local/builder.conf", "config/local/settings.conf"):
            rewrite_config(ROOT / name, old)

        # Installed host tools and compilers embed their installation prefix.
        # Preserve the old builds and let the normal commands regenerate them.
        output = Path(subprocess.check_output([
            "sh", "-ec", '. "$ROUX_ROOT/config/roux.conf"; '
            '[ ! -r "$ROUX_ROOT/config/local.conf" ] || . "$ROUX_ROOT/config/local.conf"; '
            'printf %s "${ROUX_OUT_ROOT:-$ROUX_ROOT/output}"'
        ], text=True))
        backup = None
        for name in ["host", *(p.stem for p in sorted((ROOT / "config/arch").glob("*.conf")))]:
            tree = output / name
            if (tree / "stamp").is_dir() and (tree / "log").is_dir():
                if backup is None:
                    backup = Path(tempfile.mkdtemp(prefix="before-relocate-", dir=output))
                    print(f"Preserving previous builds in {backup}")
                tree.rename(backup / name)
    MARKER.parent.mkdir(exist_ok=True)
    MARKER.write_text(f"{ROOT}\n")
    print(f"Roux is configured for {ROOT}")


if __name__ == "__main__":
    try:
        relocate()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"Cannot relocate Roux: {error}")
