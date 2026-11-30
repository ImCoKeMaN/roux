<p align="center"><img src="assets/logo.png" alt="Roux" width="640"></p>

This is the typical MustardOS source (_sauce?_) for building the rootfs from source.  It is a small, self contained build system that is generally POSIX safe!  Trying to keep this as minimal as possible to keep it easy to maintain so we have:
- One recipe per package
- A cross toolchain that builds itself
- Source cache so it can be built without being online

## Userspace Only!

- The kernel, the modules and boot files stay with each device's original BSP kernel.
- Of which of course we modify and customise to our liking, and come from the device packages in the internal repository.
- Systemd is never part of MustardOS, and Roux refuses any recipe or build that would bring it in.
  - _Keep that far away from this project!_

## Requirements

This needs a typical Linux host with a C and C++ compiler, GNU `coreutils`, `make`, `python3` (with the `packaging` module), `perl`, `bison`, `flex`, `gawk`, `patch`, `curl`, `tar`, `xz`, `bzip2`, `cmake` and `pkg-config` and possibly more when this continues to be built upon.

Meson, Ninja and `gperf` are built by Roux itself because not everything uses traditional tools...

## Usage

Run `./roux` on its own in a terminal for a menu of the common tasks. Everything in it is also a command you can simply run:

```sh
./roux toolchain               # build the cross toolchain for aarch64
./roux build pipewire          # build a package and everything it needs
./roux rootfs audio            # assemble the packages in sets/audio.list into a runtime tree
./roux overlay audio           # the same, packed as a tarball to lay over an existing rootfs
./roux -a x86_64 toolchain     # the same commands for x86_64
./roux -p h700 overlay audio   # build for one platform, with its own patches and options
```

- Builds run four parallel package jobs at a time (`ROUX_PARALLEL`)
- Utilises `ccache` when it is installed (`ROUX_CCACHE`). Set in `config/local.conf`.
- Output goes to `output/<arch>/`, platform variants to `output/<arch>/platform/<platform>/`.
- Host tools to `output/host/`.

## Optional packages

Put a normal `.roux` recipe in `recipes/custom/`. Its filename determines the package name. A custom recipe replaces the complete built-in recipe of the same name for all commands, including dependency builds and rootfs assembly. Remove the custom file to select the built-in again. A new name is available to build on demand without adding it to a package set.

For example, with `recipes/custom/my-tool.roux`, build a runtime archive for the RG35XX-H with:

```sh
./roux -p h700 package my-tool
```

Copy `output/aarch64/platform/h700/packages/my-tool-h700.tar.gz` to a matching handheld. From its root shell, in the directory containing the archive, run:

```sh
tar -xzf my-tool-h700.tar.gz -C /
```

The archive uses root-relative paths and preserves executable modes and symbolic links. Installing it replaces files at the same paths. It includes runtime dependencies outside the stock MustardOS set and custom overrides anywhere in the runtime dependency chain. Build for the same platform and release as the device.

## Moving the builder

After moving the checkout, run `./roux relocate` from its new location before starting a build. For an older checkout without a recorded location or a default cross-toolchain file, pass the old absolute path with `./roux relocate /old/path/to/roux`.

Roux updates absolute paths in the machine-local build and release settings. Generated host and architecture trees contain tools with embedded installation paths, so Roux keeps those trees under `before-relocate-*` in the output directory. The next build recreates the tools it needs. Downloads, compiler cache and release workspace remain available.

## RG35XX-H test image

Run `./roux -p h700 test-image`. Roux creates the workspace on first use.
It builds the `mustardos` set, combines it with the RG35XX-H boot image and userdata template, and writes
`workspace/device/MustardOS_RG35XX-H_<version>_<codename>.img`. The ext4 filesystem is created with fakeroot.
Use a spare card for first boot. The device expands and formats its ROMS partition during setup.

## Building a release

```sh
./roux repos                                      # clone or update frontend, internal, tool and language
./roux release RG35XX-H                           # build, verify and compress one device
./roux release all                                # build, verify and compress every device
```

- The release builder lives in `release/`, with all its important docs in `docs/release/`.
- Release settings are committed in `config/release/`, custom settings and other credentials stay never get stored.
- The release data and output live in `workspace/`. Good for what ails you!

## Layout

- `roux` is the only entry point.
- `lib/` holds the build logic of almost everything.  The glue of the entire operation.
- `tools/` holds `collect.py` and `inventory.py`, which map a rootfs image to source packages.
- `config/roux.conf` holds shared settings, and the per architecture ones.
- `config/platform/<platform>.conf` holds the per platform ones.
  - An optional `config/local.conf` overrides any of them if needed.
- `recipes/<group>/<package>.roux` describes a package, grouped into `toolchain`, `host`, `base`, `mustardos` and `libretro`.
  - Each recipe is one file in a plain text format: settings at the top, then `[options]`, `[configure]`, `[build]` and `[install]` sections written exactly as they run.
- `patches/<package>/` holds patches for every build.
  - Just like the config stuff `patches/<package>/<arch>/` for one architecture.
  - and `patches/<package>/<platform>/` for one platform.
- `files/<package>/` holds a recipe support files, such as `files/busybox/busybox.config`.
- `images/base/` and `images/user/` hold the device base images and the shared userdata image, compressed with xz.
  - Roux unpacks them into the workspace when needed, and `./roux images-export` packs changed ones back if you modified it.
- `sets/<name>.list` lists the packages that make up a rootfs or overlay.
- `release/` is the release builder, and `docs/release/` its documentation.
- `config/repos.list` names the MustardOS repositories Roux pulls in.
- `docs/DESIGN.md` explains how it all fits together and whatever else.

## Sources

- Every recipe pins a version and a SHA256 calculation.
- Roux looks for sources in `sources/`, then on the mirror named by `ROUX_MIRROR`. It only goes upstream when `ROUX_UPSTREAM=1`.
- `./roux mirror` lists the files and checksums to publish on the mirror, and `./roux fetch-all` fills `sources/` for an offline build.
