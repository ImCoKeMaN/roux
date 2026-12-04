# Device release settings

- `defaults.conf` applies to every device.
- `<device>.conf` (lower case, as in `internal/device`) overrides it for one device.
- Platform-wide facts (chip, Cedar runtime, emulator toolchain) are in `../platforms.conf`.
- Device names, platforms and rootfs partitions are in `../image.conf`.

| Setting | What it does |
|---|---|
| `DEVICE_BOOT_PARTITION` | Label of the FAT boot partition the files below are copied into |
| `DEVICE_BOOT_FILES` | Files from `internal/device/<device>/package` to copy there, as `NAME` or `NAME:PATH` (globs allowed) |
| `DEVICE_BOOT_REQUIRED` | `yes` to stop when a named boot file is missing, `no` to skip it |
| `DEVICE_RESOURCE_DTB` | Device trees written into the Rockchip resource partition |
| `DEVICE_STAMP_KERNEL`, `_DTB`, `_RAMDISK`, `_BOOTLOADER`, `_BOOT_RESOURCES` | `OFFSET LENGTH` pairs hashed into the image's integrity manifest when the part can't be found by content |
