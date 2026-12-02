# A complete image from scratch

Every step below builds from source except vendor parts (GPU drivers, bootloaders, Allwinner kernels). The RG VITA
Pro gets everything Roux can make: toolchain, kernel, modules, userland, frontend, emulators and cores.

The kernel is optional. `./roux image DEVICE` keeps the stock kernel, and `--kernel roux` only recompiles it when its
recipe, config or patches change.

## What you need

- A Linux host with about 120 GiB free.
- `gcc`, `g++`, `make`, `python3`, `perl`, `awk`, `patch`, `curl`, `git`, `tar`, `gzip`, `xz`, `bzip2` and `cmake`.
- No root access; nothing is mounted.

## RG VITA Pro: kernel and userland

```sh
git clone https://github.com/MustardOS/roux.git
cd roux
./roux setup                                 # check the host, build Roux's tools, clone frontend, internal, language
./roux toolchain                             # aarch64 cross toolchain: binutils, GCC 14, glibc
./roux boot build rg-vita-pro                # Linux 6.1 from source, its modules, the bootloader pieces
./roux image --kernel roux RG-VITA-PRO       # userland, frontend, emulators, cores, and that kernel
./roux verify RG-VITA-PRO                    # check every checksum in the image
```

- The image is `workspace/device/MustardOS_RG-VITA-PRO_<version>_<codename>.img`.
- `./roux boot build` puts the kernel parts in `workspace/boot/rg-vita-pro/`: `boot/Image`, the device tree,
  `bootloader/` and `lib/modules/6.1.141/`.
- `--kernel roux` swaps in that `Image` and its modules. Device trees, U-Boot's panel tree and `extlinux.conf` stay
  as `internal/device/rg-vita-pro/package` has them.

Write it to a card (here `/dev/sdX`; check with `lsblk` first, as this erases the card):

```sh
sudo dd if=workspace/device/MustardOS_RG-VITA-PRO_*.img of=/dev/sdX bs=4M conv=fsync status=progress
```

## Other devices

```sh
./roux image --kernel roux RK-PIXEL-2        # Pixel2: Linux 5.10 and rocknix-joypad from source
./roux image RG35XX-H                        # H700: vendor kernel, everything else from source
./roux boot build rg35xx-h                   # its device tree, boot package and boot image, to inspect or change
./roux release RG-VITA-PRO                   # image, verify and shrink for publishing
```

- Allwinner (H700, A133) kernels are vendor binaries, so `--kernel roux` leaves them as they are.
- `./roux devices` lists every device; `./roux boot list` shows which have kernel sources.
- `ROUX_IMAGE_KERNEL=roux` in `config/local.conf` makes `--kernel roux` the default.

## Where the time goes

- The toolchain and the first full userland take the longest; later runs only rebuild what changed.
- `./roux history slow` shows the slowest packages once something has been built.
- `./roux health` checks the setup at any point; `./roux disk` shows the space used.
