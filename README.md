<p align="center"><img src="assets/logo.png" alt="Roux" width="640"></p>

This is the one and only MustardOS source (_sauce?_) for building the rootfs from source. 
It is a small, self contained build system that is generally POSIX safe! 
Trying to keep this as minimal as possible to keep it easy to maintain so we have:
- One recipe per package and easy updatable
- A fancy cookbook to keep your own personal builds
- A cross toolchain that builds itself
- Source cache so it can be built without being online

## Userspace Only!

- The kernel, the modules and boot files stay with each device's original BSP kernel.
- Of which of course we modify and customise to our liking, and come from the device packages in the internal repository.
- Systemd is never part of MustardOS, and Roux refuses any recipe or build that would bring it in.
  - _Keep that far away from this project!_

## Quick start

From inside a clone of Roux:

```sh
./roux setup                 # check the host, fetch the other MustardOS repositories
./roux release RG35XX-H      # build, verify and shrink one device image
./roux release all           # every device
./roux devices               # list devices
```

- The first build takes a while, later builds reuse what is built.
- Each image release checks the libretro core recipes once before building any devices.
- Images go to `workspace/device`, shrunk downloads to `workspace/compress`.

## Requirements

- A Linux host with `gcc`, `g++`, `make`, `python3`, `perl`, `awk`, `patch`, `curl`, `git`, `tar`, `gzip`, `xz`, `bzip2` and `cmake`.
- `./roux setup` reports anything missing, then builds the rest into `output/host`:
  - `curl`, `zip`, `unzip`, `rsync`, `patch`, `file`, `pkg-config`
  - `m4`, `bison`, `flex`, `gawk`, Meson, Ninja, `gperf`, Python
  - `e2fsprogs`, `mtools`, `fakeroot`
- Roux uses its own copies first, so an older host only needs to bootstrap them.

## Usage

Run `./roux` on its own for the menu:

- Arrow keys move, Enter chooses, Esc goes back.
- `/` filters a long list as you type.
- The main menu starts with Build a device image and Package updates; everything else is grouped under Packages, System, Information and Settings.
- When the last upstream check found newer releases, a toast in the bottom right says so. F2 or a click on it opens Package updates, and Esc returns to where you were.
- Packages > Recipes lists every recipe; Enter on one shows its details, checks upstream, updates its version and checksum, or builds it.
- Running work shows its log live; logs stay in `workspace/log/roux/`.
- Settings > Builder settings edits `config/local.conf`.
- `ROUX_TUI=plain ./roux` uses numbered prompts instead.

Or run commands directly:

```sh
./roux toolchain               # cross toolchain for aarch64
./roux build pipewire          # a package and everything it needs
./roux rootfs audio            # sets/audio.list as a runtime tree
./roux overlay audio           # the same as a tarball
./roux -a x86_64 toolchain     # another architecture
./roux -p h700 overlay audio   # one platform, with its own patches and options
./roux check-cores             # check the libretro core recipes
./roux list                    # every recipe, with any update the last check found
./roux updates                 # check upstream for newer releases and commits
./roux bump portmaster         # move a recipe to the newer version found
```

- `ROUX_PARALLEL` sets parallel package jobs (four by default).
- `ccache` is used when installed (`ROUX_CCACHE`).
- Set either in `config/local.conf`.
- Output goes to `output/<arch>/`, platform builds to `output/<arch>/platform/<platform>/`, host tools to `output/host/`.

## From scratch

```sh
./roux setup && ./roux toolchain
./roux boot build rg-vita-pro
./roux image --kernel roux RG-VITA-PRO
```

- [SCRATCH.md](SCRATCH.md) walks through it, kernel and userland included.

## Boot and kernels

```sh
./roux boot list                       # devices with kernel and boot sources in boot/
./roux boot build rg-vita-pro          # kernel, device tree and bootloader into workspace/boot/
./roux boot build all
```

- Allwinner: device tree, boot package and boot image around the vendor kernel.
- Rockchip: the kernel built from source (`recipes/kernel/`), its modules, and the vendor bootloader.

## Upkeep

```sh
./roux health                          # host, toolchains, repositories, cores, kits and boot sources
./roux devices                         # every device at a glance; ./roux device RG35XX-H for one
./roux disk                            # where the space goes
./roux tidy builds                     # list finished build trees; add --yes to remove them
./roux history failed                  # packages failing now (also: recent, slow)
```

## Base images

```sh
./roux base list                       # devices and their parts
./roux base unpack RG35XX-H            # parts into workspace/base-edit/rg35xx-h/
./roux base pack RG35XX-H              # pack back only what changed
./roux base rip NEW-DEVICE /dev/sdX    # start a new device from its stock card or image
./roux base new NEW-DEVICE disk.img    # the same without the stock rootfs report
```

- Each device has `images/base/<device>/` with `layout.json`, `loader.img.xz` and one `.img.xz` per partition, so BOOT can change on its own.
- `rip` keeps the stock modules, firmware, vendor libraries, boot files and a report in `workspace/rip/<device>/`.
- MBR cards become GPT where the start of the card allows it.
- `images/user/userdata.img.xz` is the shared userdata image (`base unpack userdata`, `base pack userdata`).

## Optional packages

Put a recipe in `recipes/custom/`. It replaces the built-in recipe of the same name, or adds a new one.

```sh
./roux -p h700 package my-tool                   # output/aarch64/platform/h700/packages/my-tool-h700.tar.gz
tar -xzf my-tool-h700.tar.gz -C /                # on the device, as root
```

- The archive carries the runtime dependencies MustardOS lacks.
- Build for the same platform and release as the device.

## Cookbooks

A cookbook picks which emulators, applications and libretro cores an image carries. The MustardOS system is always in it.

```sh
./roux cookbook make gb-only libretro-gambatte   # cookbooks/gb-only.list
./roux cookbook make no-cores --except 'libretro-*'
./roux image --cookbook gb-only RG35XX-H
```

- What the picked packages need is added, such as zulu for libretro-freej2me.
- A cookbook is one file, `cookbooks/<name>.list`. Packages come first; `-name` lines leave a package out of what an
  `@set` brings in. An optional `[capability]` section switches features off (`network = no`), and `[prune]` lists
  paths to take out of the image.
- `cookbooks/low-fat-mustard.list` is a complete example: Pickles as the only emulator, the standard theme, four
  applications, no networking, Bluetooth, HDMI, PortMaster, themes or third-party applications. Build it with
  `./roux image --cookbook low-fat-mustard RG35XX-H`.
- `./roux cookbook list` and `show NAME` say what each holds. `mustardos` is everything.
- The menu's Cookbooks entry ticks packages from a list, and image builds ask which cookbook to use.
- The core catalogue lists only the installed cores and emulators.

## Libretro cores

- One folder per core in `recipes/libretro/<core>/`, with its manifest in `files/libretro/<core>/` and patches in `patches/libretro/<core>/`.
- See `recipes/libretro/README.md` to add one.

## Moving the builder

```sh
./roux relocate                  # after moving the checkout
./roux relocate /old/path/roux   # from an older checkout
```

- Host and toolchain trees move aside to `before-relocate-*` and rebuild when needed.

## Layout

- `roux` is the only entry point.
- `lib/` holds the build logic of almost everything.  The glue of the entire operation.
- `recipes/<group>/` holds one `.roux` recipe per package: settings, then `[options]`, `[configure]`, `[build]` and `[install]`.
- `patches/<package>/` holds patches, with `<arch>/` and `<platform>/` folders for one architecture or platform.
- `files/<package>/` holds a recipe's support files, such as `files/busybox/busybox.config`.
- `sets/<name>.list` lists the packages in a rootfs or overlay.
- `cookbooks/<name>.list` are sets made by `./roux cookbook`.
- `config/` holds shared, architecture, platform and release settings, with `config/local.conf` overriding any of them.
- `release/` is the release builder. Good for what ails you!
- `tools/` holds the base image, rip, catalogue and inventory tools.
- `DESIGN.md` explains how it all fits together and whatever else.

## Sources

- Every recipe pins a version and a SHA256.
- Roux looks in `sources/`, then the mirror in `ROUX_MIRROR`, then upstream (`ROUX_UPSTREAM`, on by default).
- `./roux mirror` lists files to publish on a mirror, `./roux fetch-all` fills `sources/` for an offline build.

