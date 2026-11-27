#!/bin/sh

# Frees memory before a heavy build and between device images. It needs root, so it
# is skipped quietly when the build is not running elevated.

MEMINFO_KB() {
	awk -v KEY="$1:" '$1 == KEY { print $2; exit }' /proc/meminfo 2>/dev/null
}

PREPARE_MEMORY() {
	[ "${MEMORY_PREPARED:-0}" -eq 1 ] && return 0
	MEMORY_PREPARED=1
	export MEMORY_PREPARED
	CLEAR_MEMORY
}

CLEAR_MEMORY() {
	[ "$(id -u)" -eq 0 ] || return 0

	BEFORE_AVAILABLE=$(MEMINFO_KB MemAvailable)
	MEMORY_FLOOR_KB=${MEMORY_FLOOR_KB:-4194304}
	case "$BEFORE_AVAILABLE:$MEMORY_FLOOR_KB" in
		*[!0-9:]*) ;;
		*) [ "$BEFORE_AVAILABLE" -ge "$MEMORY_FLOOR_KB" ] && return 0 ;;
	esac

	printf '\nRelieving memory pressure for the build\n'
	sync
	printf '\t- Dropping page cache\n'
	printf '3' >/proc/sys/vm/drop_caches 2>/dev/null || printf '\t  Unable to drop the page cache\n'

	SWAP_TOTAL=$(MEMINFO_KB SwapTotal)
	SWAP_FREE=$(MEMINFO_KB SwapFree)
	SWAP_USED=$(( ${SWAP_TOTAL:-0} - ${SWAP_FREE:-0} ))
	MEMORY_AVAILABLE=$(MEMINFO_KB MemAvailable)
	SWAP_MARGIN=2097152

	if [ "$SWAP_USED" -le 0 ]; then
		printf '\t- Swap is already empty\n'
	elif [ "$((SWAP_USED + SWAP_MARGIN))" -ge "${MEMORY_AVAILABLE:-0}" ]; then
		printf '\t- Leaving swap alone; %s MiB in swap needs more than the %s MiB available\n' \
			"$((SWAP_USED / 1024))" "$((${MEMORY_AVAILABLE:-0} / 1024))"
	elif command -v swapoff >/dev/null 2>&1 && command -v swapon >/dev/null 2>&1; then
		printf '\t- Moving %s MiB of swap back into memory\n' "$((SWAP_USED / 1024))"
		# Each device goes back on with its own priority. swapon -a would only
		# restore fstab entries, and zram swap is usually set up elsewhere.
		awk 'NR > 1 { print $1, $5 }' /proc/swaps 2>/dev/null | while read -r SWAP_DEVICE SWAP_PRIORITY; do
			[ -n "$SWAP_DEVICE" ] || continue
			if ! swapoff "$SWAP_DEVICE"; then
				printf '\t  Unable to empty %s; continuing\n' "$SWAP_DEVICE"
				continue
			fi
			case "$SWAP_PRIORITY" in
				'' | *[!0-9-]*) swapon "$SWAP_DEVICE" ;;
				*) swapon -p "$SWAP_PRIORITY" "$SWAP_DEVICE" ;;
			esac || printf '\t  Unable to re-enable %s; check swapon --show\n' "$SWAP_DEVICE"
		done
	fi

	[ -w /proc/sys/vm/compact_memory ] && printf '1' >/proc/sys/vm/compact_memory 2>/dev/null

	AFTER_AVAILABLE=$(MEMINFO_KB MemAvailable)
	printf '\t- Available memory: %s MiB before, %s MiB now\n' \
		"$((${BEFORE_AVAILABLE:-0} / 1024))" "$((${AFTER_AVAILABLE:-0} / 1024))"
}

if [ "${1:-}" = run ]; then
	MEMORY_PREPARED=0
	PREPARE_MEMORY
fi
