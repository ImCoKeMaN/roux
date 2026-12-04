"""Hash a release tree using the byte ordering and records of manifest format 1."""
import hashlib
import os
import stat
import sys


def entries(directory):
    with os.scandir(directory) as children:
        for child in children:
            if child.is_dir(follow_symlinks=False):
                yield from entries(child.path)
            elif child.is_symlink() or child.is_file(follow_symlinks=False):
                yield child.path


def tree_digest(root):
    os.chdir(root)
    tree = hashlib.sha256()
    for path in sorted(entries(b".")):
        mode = os.lstat(path).st_mode
        if stat.S_ISLNK(mode):
            # The original shell writer strips trailing newlines from readlink.
            tree.update(b"link|" + path + b"|" + os.readlink(path).rstrip(b"\n") + b"\n")
        else:
            digest = hashlib.sha256()
            with open(path, "rb") as source:
                for chunk in iter(lambda: source.read(1024 * 1024), b""):
                    digest.update(chunk)
            # GNU sha256sum prefixes its printed digest when it escapes the filename.
            prefix = b"\\" if any(c in path for c in (b"\\", b"\r", b"\n")) else b""
            permissions = format(stat.S_IMODE(mode), "o").encode("ascii")
            tree.update(b"file|" + path + b"|" + permissions + b"|" + prefix +
                        digest.hexdigest().encode("ascii") + b"\n")
    return tree.hexdigest()


if __name__ == "__main__":
    try:
        print(tree_digest(sys.argv[1]))
    except OSError as error:
        sys.exit(str(error))
