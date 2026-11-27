import os, subprocess, sys, json, concurrent.futures as cf
READELF = os.path.expanduser("~/Repo/MustardOS/roux/output/aarch64/toolchain/bin/aarch64-roux-linux-gnu-readelf")
root, out = sys.argv[1], sys.argv[2]

def walk():
    for dp, dns, fns in os.walk(root):
        rel = dp[len(root):] or "/"
        if rel == "/opt/muos" or rel.startswith("/opt/muos/") or rel.startswith(("/proc", "/sys", "/dev", "/run", "/tmp")):
            dns[:] = []
            continue
        for n in fns:
            yield os.path.join(dp, n)

def info(path):
    rel = path[len(root):]
    try:
        st = os.lstat(path)
    except OSError:
        return None
    if os.path.islink(path):
        return {"path": rel, "type": "link", "target": os.readlink(path)}
    entry = {"path": rel, "type": "file", "size": st.st_size, "exec": bool(st.st_mode & 0o111)}
    try:
        with open(path, "rb") as h:
            head = h.read(5)
    except OSError:
        return entry
    if head[:4] == b"\x7fELF":
        entry["elf"] = 32 if head[4] == 1 else 64
        d = subprocess.run([READELF, "-dW", path], capture_output=True, text=True).stdout
        entry["needed"] = [l.split("[", 1)[1].rstrip("]") for l in d.splitlines() if "(NEEDED)" in l]
        so = [l.split("[", 1)[1].rstrip("]") for l in d.splitlines() if "(SONAME)" in l]
        if so:
            entry["soname"] = so[0]
    return entry

with cf.ThreadPoolExecutor(16) as pool:
    items = [i for i in pool.map(info, walk()) if i]
json.dump(items, open(out, "w"))
print(len(items), sum(1 for i in items if "elf" in i))
