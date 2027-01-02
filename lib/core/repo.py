"""Clear what an update can safely replace in a repository, and name what it cannot."""
import os
import shutil
import subprocess
import sys
import time

WRITTEN_BY_ROUX = ("device/common/pack/", "common/generated/", "mux/en.json")


def git(repo, *words, check=True):
    done = subprocess.run(["git", "-C", repo, *words], capture_output=True, check=False)
    if check and done.returncode:
        sys.exit(done.stderr.decode("utf-8", "replace").strip())
    return done.stdout.decode("utf-8", "surrogateescape")


def names(repo, *words):
    return {name for name in git(repo, *words).split("\0") if name}


def same_as(repo, name, version):
    path = os.path.join(repo, name)
    theirs = git(repo, "rev-parse", "--verify", "--quiet", version + ":" + name, check=False).strip()
    if os.path.islink(path) or not os.path.isfile(path):
        return not theirs and not os.path.lexists(path)
    return git(repo, "hash-object", "--", name).strip() == theirs


def main():
    repo, keep = sys.argv[1:]
    incoming = names(repo, "diff", "-z", "--name-only", "--no-renames", "HEAD", "@{u}")
    tracked = names(repo, "ls-files", "-z")
    changed = names(repo, "diff", "-z", "--name-only", "--no-renames", "HEAD") & incoming
    changed |= {name for name in incoming - tracked if os.path.lexists(os.path.join(repo, name))}
    same = {name for name in changed if same_as(repo, name, "@{u}") or name in tracked and same_as(repo, name, "HEAD")}
    ours = {name for name in changed - same if name.startswith(WRITTEN_BY_ROUX)}
    blocked = sorted(changed - same - ours)
    if blocked:
        print("\n".join("  " + name for name in blocked[:10]))
        if len(blocked) > 10:
            print(f"  and {len(blocked) - 10} more")
        print("Your changes are as they were. To update and keep them, run:")
        print(f"  git -C {repo} stash --include-untracked")
        print("  ./roux")
        print(f"  git -C {repo} stash pop")
        return 1
    folder = os.path.join(keep, os.path.basename(repo) + time.strftime("-%Y%m%d-%H%M%S"))
    for name in sorted(same | ours):
        path = os.path.join(repo, name)
        if name in ours and os.path.lexists(path):
            target = os.path.join(folder, name)
            os.makedirs(os.path.dirname(target), exist_ok=True)
            shutil.move(path, target)
        elif os.path.lexists(path):
            os.unlink(path)
        if git(repo, "ls-tree", "HEAD", "--", name):
            git(repo, "checkout", "HEAD", "--", name)
    return 0


sys.exit(main())
