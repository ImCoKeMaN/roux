#!/bin/sh
# Runs on the device for ./roux frontend push: reads a tar of the frontend's files on stdin and
# lays it over /opt/muos/frontend. The first push backs the old frontend up to the storage card,
# files are staged first and only moved from inside the staging folder, and setuid, setgid and
# non-root groups are kept.
set -eu

STAGE=/opt/muos/.frontend-stage
TARGET=/opt/muos/frontend
BACKUP=/mnt/mmc/roux-frontend-backup.tar.gz
SPECIAL=/opt/muos/.frontend-special

if [ ! -s "$BACKUP" ]; then
	tar cf - -C /opt/muos frontend | gzip >"$BACKUP.part"
	mv "$BACKUP.part" "$BACKUP"
fi
printf 'Backup of the frontend before the first push: %s\n' "$BACKUP"

find "$TARGET" -type f \( -perm -4000 -o -perm -2000 -o ! -group 0 \) -exec ls -ln {} + |
	awk 'BEGIN { split("256 128 64 32 16 8 4 2 1", w, " ") }
	{
		p = $1; m = 0; s = 0
		for (i = 2; i <= 10; i++) {
			c = substr(p, i, 1)
			if (c == "r" || c == "w" || c == "x" || c == "s" || c == "t") m += w[i - 1]
			if ((c == "s" || c == "S") && i == 4) s += 4
			if ((c == "s" || c == "S") && i == 7) s += 2
		}
		printf "%d%03o %s %s\n", s, m, $4, $9
	}' >"$SPECIAL"

rm -rf "$STAGE"
mkdir -p "$STAGE"
tar xof - -C "$STAGE"

cd "$STAGE"
[ "$(pwd)" = "$STAGE" ] || {
	printf 'Not in the staging folder, stopping\n'
	exit 1
}

COUNT=$(find . -type f | wc -l)
[ "$COUNT" -gt 0 ] || {
	printf 'Nothing was staged, stopping\n'
	exit 1
}

find . -type f | while IFS= read -r FILE; do
	DEST="$TARGET/${FILE#./}"
	mkdir -p "$(dirname "$DEST")"
	mv -f "$STAGE/${FILE#./}" "$DEST"
done

cd /
rm -rf "$STAGE"

while read -r MODE GROUP FILE; do
	[ -f "$FILE" ] || continue
	chown "0:$GROUP" "$FILE"
	chmod "$MODE" "$FILE"
done <"$SPECIAL"
rm -f "$SPECIAL"

printf 'Pushed %s files into %s\n' "$COUNT" "$TARGET"
