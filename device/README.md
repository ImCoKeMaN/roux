# Devices

Everything about a device is in its own folder, named in lower case:

| In `<device>/`  | What it holds                                             |
| --------------- | --------------------------------------------------------- |
| `settings.json` | Its screen, audio, battery, LEDs and other hardware       |
| `device.conf`   | Its platform, and how its image is made                   |
| `files/`        | Kernel, modules and other files copied onto the device    |
| `boot/`         | Sources for its kernel and boot parts, see `docs/BOOT.md` |
| `base/`         | Its stock partitions, which every image starts from       |

- `common/` holds the defaults for every device, and the userdata image.
- `platform/<platform>/` holds what devices with the same chip share.
- Emulator button maps stay in `internal/device/<device>/control`.
- `./roux device add DEVICE PLATFORM` makes the folder and lists what is left.

## Hardware settings

- `settings.json` has only what is different on that device.
- `common/` is read first, then the platform, then the device. The last one to
  set something wins, and `""` clears it.
- The image gets each setting as a file, so `screen` and `width`
  become `/opt/muos/device/config/screen/width`.
- Values are whole numbers, text or a list, which becomes one line per item.
- `./roux device settings DEVICE` shows the result for one device, and
  `./roux check-devices` checks them all.

## Image settings

- `DEVICE_PLATFORM` is the only line `device.conf` needs.
- `DEVICE_TITLE`: maker and model, the same as on the website. Release files are
  named after it, as in `MustardOS_Anbernic-RG35XX-H_2703.img.xz`: an underscore
  between sections and a hyphen inside one. Without it they use the folder name.
- `DEVICE_COOKBOOK`: the cookbook a device is made for, such as
  `low-fat-mustard` when it has little memory. Any other cookbook still builds,
  with a warning.
- `common/defaults.conf` has the default for every other line.
- `PLATFORM_VULKAN` here overrides the platform's, as `gcs-h36s` does.

- `DEVICE_BOOT_PARTITION`: label of the FAT boot partition the files below are
  copied into
- `DEVICE_BOOT_FILES`: files from `files/package` to copy
  there, as `NAME` or `NAME:PATH` (globs allowed)
- `DEVICE_BOOT_REQUIRED`: `yes` to stop when a named boot file is missing, `no`
  to skip it
- `DEVICE_HIDE_ROOTFS`: `yes` to hide the root partition from file system
  detection, for a maker's system that would mount it. It still mounts as ext4
- `DEVICE_BOOT_LOGO`: path in that partition for a boot logo drawn from the
  image's own theme, as the device's `UPDATE_BOOTLOGO` would, turned by
  `screen/bootlogo_rotate`. Empty keeps the stock logo
- `DEVICE_BOOT_CHARGE`: path for the charging logo, drawn from the theme's
  `charge` image or else the boot logo
- `DEVICE_RESOURCE_DTB`: device trees written into the Rockchip
  resource partition
- `DEVICE_STAMP_KERNEL`, `_DTB`, `_RAMDISK`, `_BOOTLOADER`, `_BOOT_RESOURCES`:
  `OFFSET LENGTH` pairs hashed into the image's integrity manifest when the part
  can't be found by content
