#!/bin/sh
set -eu

FILE_MODE() {
	if command -v stat >/dev/null 2>&1; then
		stat -c '%a' "$1"
		return
	fi

	ls -ldn "$1" | awk '{
		p = $1; m = 0
		split("256 128 64 32 16 8 4 2 1", w, " ")
		for (i = 2; i <= 10; i++) {
			c = substr(p, i, 1)
			if (c == "r" || c == "w" || c == "x" || c == "s" || c == "t") m += w[i - 1]
		}
		c = substr(p, 4, 1); if (c == "s" || c == "S") m += 2048
		c = substr(p, 7, 1); if (c == "s" || c == "S") m += 1024
		c = substr(p, 10, 1); if (c == "t" || c == "T") m += 512
		printf "%o\n", m
	}'
}

TREE_DIGEST() {
	TREE_ROOT=$1
	[ -d "$TREE_ROOT" ] || return 1

	(
		cd "$TREE_ROOT" || exit 1
		find . \( -type f -o -type l \) -print | LC_ALL=C sort | while IFS= read -r TREE_ENTRY; do
			if [ -L "$TREE_ENTRY" ]; then
				printf 'link|%s|%s\n' "$TREE_ENTRY" "$(readlink "$TREE_ENTRY")"
			elif [ -f "$TREE_ENTRY" ]; then
				TREE_MODE=$(FILE_MODE "$TREE_ENTRY") || exit 1
				TREE_HASH=$(sha256sum "$TREE_ENTRY") || exit 1
				TREE_HASH=${TREE_HASH%% *}
				printf 'file|%s|%s|%s\n' "$TREE_ENTRY" "$TREE_MODE" "$TREE_HASH"
			fi
		done
	) | sha256sum | cut -d ' ' -f 1
}

TREE_DIGEST "$1"
