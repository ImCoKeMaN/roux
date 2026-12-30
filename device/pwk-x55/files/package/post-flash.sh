MUOS_ROOT=/muos-root
MUOS_BOOT=
while read -r MUOS_DEVICE MUOS_MOUNT MUOS_REST; do
	[ "$MUOS_MOUNT" != /flash ] || MUOS_BOOT=$MUOS_DEVICE
done </proc/mounts
echo 0 >/proc/sys/kernel/printk
mkdir -p "$MUOS_ROOT"
if mount -t ext4 -o rw,noatime "${MUOS_BOOT%3}4" "$MUOS_ROOT" && [ -x "$MUOS_ROOT/sbin/init" ]; then
	umount -l /flash
	for MUOS_MOVE in dev proc sys run; do
		[ -d "/$MUOS_MOVE" ] && [ -d "$MUOS_ROOT/$MUOS_MOVE" ] && /usr/bin/busybox mount --move "/$MUOS_MOVE" "$MUOS_ROOT/$MUOS_MOVE"
	done
	exec /usr/bin/busybox switch_root -c /dev/null "$MUOS_ROOT" /sbin/init
fi
