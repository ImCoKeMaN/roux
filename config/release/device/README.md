# Device release settings

`defaults.conf` applies to every device; `<device>.conf` (lower case, as in `internal/device`) overrides it.

| Setting | Meaning |
|---|---|
| `DEVICE_BOOT_PARTITION` | Label of the FAT boot partition the files below are copied into |
| `DEVICE_BOOT_FILES` | Files from `internal/device/<device>/package` to copy there, as `NAME` or `NAME:PATH` (globs allowed) |
| `DEVICE_BOOT_REQUIRED` | `yes` to fail when a named boot file is missing, `no` to skip it |
| `DEVICE_RESOURCE_DTB` | Device tree(s) written into the Rockchip resource partition |
| `DEVICE_STAMP_KERNEL`, `_DTB`, `_RAMDISK`, `_BOOTLOADER`, `_BOOT_RESOURCES` | `OFFSET LENGTH` pairs hashed into the image's integrity manifest when the component cannot be found by content |

Platform-wide facts (chip, Cedar runtime, emulator toolchain) are in `../platforms.conf`; device names, platforms and
rootfs partitions in `../image.conf`.
