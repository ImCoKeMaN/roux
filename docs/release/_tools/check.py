import glob
import os
import re
import sys

os.chdir(sys.argv[1] if len(sys.argv) > 1 else ".")
problems = 0
for page in sorted(glob.glob("**/*.html", recursive=True)):
    if page.startswith(("_archive", "_tools", "assets")):
        continue
    text = open(page).read()
    for link in re.findall(r'<[a-zA-Z][^<>]*?\s(?:href|src)="([^"]+)"', text):
        if link.startswith(("http:", "https:", "mailto:")):
            continue
        path, _, fragment = link.partition("#")
        target = os.path.normpath(os.path.join(os.path.dirname(page), path)) if path else page
        if not os.path.exists(target):
            print("BROKEN    %s -> %s" % (page, link))
            problems += 1
        elif fragment and 'id="%s"' % fragment not in open(target).read():
            print("NOANCHOR  %s -> %s" % (page, link))
            problems += 1
    for number, line in enumerate(text.splitlines(), 1):
        bad = sorted({c for c in line if ord(c) > 127})
        if bad:
            print("NONASCII  %s:%d %s" % (page, number, " ".join(bad)))
            problems += 1
print("%d problem(s)" % problems)
sys.exit(1 if problems else 0)
