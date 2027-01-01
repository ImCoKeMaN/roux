# Boot sources

Each device's kernel and bootloader parts are in `device/<device>/boot/`.

```sh
./roux boot list                 # devices and what each one builds
./roux boot build rg35xx-h       # into workspace/boot/rg35xx-h
./roux boot build all
# the base kit's boot partition, to compare against
./roux boot unpack rg35xx-h
```

## Allwinner (H700, A133)

- `device.dts` is the device tree, compiled to `dtb.bin`.
- `boot_package.cfg` says what `dragonsecboot` packs into `boot_package.fex`
  (U-Boot, monitor, SCP or dtbo, dtb).
- `bootimg.json` is the Android boot image header, kernel command line included.
- `kernel.xz` and `ramdisk.gz` are the vendor kernel and ramdisk.
- `boot0.img.xz`, `env.img.xz`, `u-boot.bin.xz`, `monitor.bin.xz`, `scp.bin.xz`
  and `dtbo.bin.xz` are vendor pieces.
- Out comes `boot0.img`, `boot_package.fex`, `env.img`, `boot.img`, `dtb.bin`
  and `SHA256SUMS`.
- The first loader in each H700 `base/loader.img.xz` can reuse its saved memory
  training, which saves about 2.2 seconds. `lib/tools/boot/h700_training.py` adds
  that to a new base kit. `board/training_skip` in the settings turns it on.

## Rockchip (RK3326, RK3576)

- `boot.json` names the kernel recipe, from `packages/recipes/kernel/`, and the
  device tree.
- Kernel configs and extra device trees sit in `packages/files/linux-rk3326`
  and `packages/files/linux-rk3576`.
- `idbloader.img.xz`, `uboot.img.xz` or `u-boot.img.xz` and `resource.img.xz`
  are the vendor bootloaders.
- `boot.ini` or `extlinux.conf`, logos, and vendor modules in `boot/modules/`.
- Out comes `boot/` (Image, device tree, boot files), `bootloader/`
  and `lib/modules/<version>/`.
- The V10's U-Boot draws its version over the boot logo.
  `python3 lib/release/uboot.py loader.img` stops that, run on the `loader.img`
  from `./roux base unpack`.

## Actions (ATM7039S)

- `boot.json` names the kernel recipe, the device tree, the load address and the
  kernel command line.
- The kernel is Linux 3.10, built with GCC 4.9 from `host-gcc-legacy`. Its
  settings and device trees are in `packages/files/linux-atm7039`.
- Out come `uImage`, `ramdisk.img`, `kernel.dtb` and `uEnv.txt` for the FAT
  partition. U-Boot needs all four.
- `ramdisk.img` holds `rootcheck`, which repairs the root partition before
  startup.
- `fbcon=map:2` names a screen the device doesn't have, which keeps text off the
  logo. Never use `map:1`: that is HDMI, which has no memory at startup, so the
  kernel crashes.
- To watch it start, edit `uEnv.txt` on the card. Take out `quiet`, `loglevel=3`
  and `fbcon=map:2`, then add `console=tty0`. U-Boot always adds
  `console=ttyS3`, so without `console=tty0` the kernel only prints to the
  serial port.
- U-Boot shows `boot_logo.bmp.gz` at power-on and `charger_logo.bmp.gz` while
  charging.
- The vendor U-Boot stays in the base kit, taken from the muOS 2311 card image.

## Allwinner started from the card (A33)

- The Miyoo A30 keeps its U-Boot and stock system in its own flash. U-Boot looks
  for `uimage` and `rootfs.ramfs` on the card first. Without the card, the stock
  system starts.
- `uimage.xz` is the maker's kernel, and `boot/modules/` has the maker's
  graphics and button modules.
- `kernel_start` in `boot.json` goes into the header of `uimage`. U-Boot loads
  the file to `0x40008000` and doesn't move it, so the kernel starts 64 bytes
  later, after the header.
- `linux-a33` only builds what that kernel lacks: exFAT, FUSE and the ramdisk.
  It uses public source for the same version with the maker's options, which are
  in `packages/files/linux-a33/config`.
- `ramdisk_size` in `boot.json` is the size U-Boot always hands over. The
  ramdisk is filled up to it with zeros.
- `ramdisk_logo` in `boot.json` is a picture from `internal`. It goes into the
  ramdisk turned the way `screen.splash_rotate` says, and `rootcheck` draws it
  as soon as the screen is ready.
- U-Boot turns the A30 off at every start unless the power button is held, so a
  hardware reset ends in a power off. `board.soft_restart` in `settings.json`
  makes a restart stop everything and start the system again without a reset.
- U-Boot's kernel command line can't be changed, so `rootcheck` reads its
  options from `packages/files/linux-a33/rootcheck.conf`. With `log=` it writes
  `rootcheck.log` to that partition when it can't start the system.

## SigmaStar taking over from the maker's firmware (SSD202D)

- The Miyoo Mini, Mini v4, Mini Plus and Mini Flip start the maker's Linux from
  their own flash. It runs `.tmp_update/runtime.sh` from the card on the Plus
  and Flip, and `.tmp_update/updater` on the others.
- `start` from `packages/files/linux-ssd202d` goes to the card under that name.
  It loads ext4, opens the root partition and restarts the maker's `init` as
  MustardOS. Nothing is written to the device.
- When it can't start the system it writes the reason to `mustardos.txt` on the
  card's first partition.
- `linux-ssd202d` only builds modules the maker's kernel lacks, listed in
  `packages/files/linux-ssd202d/modules`, along with exFAT.
- Those modules have to match the maker's kernel exactly. The settings in
  `fragment.config` and GCC 8.2 from `host-gcc-8` make the maker's own modules
  come out the same as theirs, so don't change either without comparing again.
- `boot_modules` in `boot.json` are the modules `start` needs before the root
  partition is open.

## Devices still to come

- `mgx-zero40`, `pwk-v20`, `pwk-v90s` and `xu20-v32` have boot sources but no
  base kit or `device.conf` yet.
