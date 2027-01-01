import filecmp
import os
import stat
import sys


def keep(old, new):
    waiting = [""]
    while waiting:
        folder = waiting.pop()
        with os.scandir(os.path.join(new, folder)) as entries:
            for entry in entries:
                name = os.path.join(folder, entry.name)
                if entry.is_dir(follow_symlinks=False):
                    waiting.append(name)
                    continue
                before = os.path.join(old, name)
                try:
                    was, now = os.lstat(before), entry.stat(follow_symlinks=False)
                except OSError:
                    continue
                if was.st_mtime_ns == now.st_mtime_ns or stat.S_IFMT(was.st_mode) != stat.S_IFMT(now.st_mode):
                    continue
                if entry.is_symlink():
                    same = os.readlink(before) == os.readlink(entry.path)
                else:
                    same = was.st_size == now.st_size and now.st_nlink == 1 and filecmp.cmp(before, entry.path, shallow=False)
                if same:
                    os.utime(entry.path, ns=(was.st_atime_ns, was.st_mtime_ns), follow_symlinks=False)


if __name__ == "__main__":
    keep(sys.argv[1], sys.argv[2])
