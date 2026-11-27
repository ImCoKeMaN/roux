<p align="center"><img src="docs/assets/roux-logo.png" alt="Roux" width="640"></p>

# Roux

Roux builds the MustardOS root filesystem from source. It is a small, self-contained build system in
POSIX shell: one recipe per package, a cross toolchain it builds itself, and a source mirror it controls, so a build
never depends on an upstream site being online.

Roux builds userspace only. Kernels, kernel modules and boot files stay with each device's original BSP kernel, which
MustardOS modifies itself, and come from the device packages in the internal repository. systemd is never part of
MustardOS, and Roux refuses any recipe or build that would bring it in.

## Requirements

A Linux host with a C and C++ compiler, GNU coreutils, `make`, `python3` (with the `packaging` module), `perl`, `bison`, `flex`,
`gawk`, `patch`, `curl`, `tar`, `xz`, `bzip2`, `cmake` and `pkg-config`. Meson, Ninja and gperf are built by Roux
itself.

## Use

Run `./roux` on its own in a terminal for a menu of the common tasks. Everything in it is also a command:

```sh
./roux toolchain            # build the cross toolchain for aarch64
./roux build pipewire       # build a package and everything it needs
./roux rootfs audio         # assemble the packages in sets/audio.list into a runtime tree
./roux overlay audio        # the same, packed as a tarball to lay over an existing rootfs
./roux -a x86_64 toolchain  # the same commands for x86_64
./roux -p h700 overlay audio # build for one platform, with its own patches and options
```

Builds run four packages at a time (`ROUX_PARALLEL`) and use ccache when it is installed (`ROUX_CCACHE`). Set either
in `config/local.conf`.

Output goes to `output/<arch>/`, platform variants to `output/<arch>/platform/<platform>/`, and host tools to
`output/host/`.

## Building a release

```sh
./roux repos                                         # clone or update frontend, internal, tool and language
./roux workspace-init /path/to/existing/release      # bring in rootfs images, cores and settings
./roux release run rootfs-all                        # build every device image
./roux release run compress-all                      # compress them for download
```

The release builder lives in `release/`, with its documentation in `docs/release/`. Release settings are committed in
`config/release/`, personal settings and upload credentials stay in the uncommitted `config/local/`, and the release
data and output live in `workspace/`, which is never committed. `frontend`, `internal`, `tool` and `language` stay independent repositories that Roux pulls
in. Set `ROUX_REPO_ROOT` in `config/local.conf` to where they are checked out.

## Layout

- `roux` is the only entry point.
- `lib/` holds the build logic: the recipe reader and cache, the parallel scheduler, fetching, build styles, the build
  driver, rootfs assembly, the release integration and the menu.
- `tools/` holds `collect.py` and `inventory.py`, which map a rootfs image to source packages.
- `config/roux.conf` holds shared settings, `config/arch/<arch>.conf` the per-architecture ones,
  `config/platform/<platform>.conf` the per-platform ones, and an optional `config/local.conf` overrides any of them
  without being committed.
- `recipes/<group>/<package>.roux` describes one package, grouped into `toolchain`, `host`, `base`, `mustardos` and
  `libretro`. Each recipe is one file in Roux's own plain-text format: settings at the top, then
  `[options]`, `[configure]`, `[build]` and `[install]` sections written exactly as they run.
- `patches/<package>/` holds patches for every build, `patches/<package>/<arch>/` for one architecture and
  `patches/<package>/<platform>/` for one platform.
- `files/<package>/` holds a recipe's support files, such as `files/busybox/busybox.config`.
- `images/base/` and `images/user/` hold the device base images and the shared userdata image, compressed with xz.
  Roux unpacks them into the workspace when needed, and `./roux images-export` packs changed ones back.
- `sets/<name>.list` lists the packages that make up a rootfs or overlay.
- `release/` is the release builder, and `docs/release/` its documentation.
- `config/repos.list` names the MustardOS repositories Roux pulls in.
- `docs/DESIGN.md` explains how it all fits together.

Roux is a normal Git repository with no Git LFS, and no committed file is over 100MB. Sources, build output, the release workspace, `config/local.conf` and
`config/local/` are never committed.

## Sources

Every recipe pins a version and a SHA256. Roux looks for sources in `sources/`, then on the mirror named by
`ROUX_MIRROR`, and only goes upstream when `ROUX_UPSTREAM=1`. `./roux mirror` lists the files and checksums to publish
on the mirror, and `./roux fetch-all` fills `sources/` for an offline build.
