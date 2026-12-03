# Roux Design

## Goals

- Build the whole MustardOS userland from source with one tool that MustardOS owns.
- Use one base package list and one version per package across H700, A133, VITA, PIXEL2, G350 and x86_64. The stock inventories guide package selection for that shared list.
- Never depend on an upstream site at build time. Sources come from our own mirror and are checked by SHA256.
- NEVER include systemd or similar dependencies.
- Keep the system minimal. A package is only in a rootfs when something MustardOS ships needs it.
- Let tinkerers build their own rootfs and drop it into the existing base images and release builder.

## What Roux does not build

- Allwinner kernels, which stay the vendor's binaries; Roux repacks their boot images and device trees. Rockchip
  kernels and modules are built from source (see Boot and kernels), and `./roux image --kernel roux` uses them.
- The MustardOS frontend, internal scripts, emulators and cores. These keep their own repositories and are laid
  over the Roux rootfs by the release builder, exactly as today.
- Vendor GPU userspace (Mali, PowerVR, Rockchip RGA and MPP). These are binary blobs that match each BSP kernel and
  are carried per platform as overlays.

## systemd

systemd should NEVER be part of MustardOS, at any stage. Roux refuses a recipe that is named for systemd or depends on it,
and fails any build that installs systemd, `systemctl` or elogind. Packages are configured with their systemd, logind
and service-file options turned off, and stray systemd unit folders are removed from every install tree.

## Commands

```sh
./roux toolchain                 # build the aarch64 cross toolchain
./roux build pipewire            # build a package and everything it needs
./roux rootfs audio              # assemble the packages in sets/audio.list
./roux overlay audio             # the same, packed as a tarball to lay over an existing rootfs
./roux -a x86_64 toolchain       # the same commands for another architecture
./roux -p h700 overlay audio     # build for one platform, with its own patches and options
./roux list                      # every recipe with its version and kind
./roux mirror                    # every source file with its checksum, for the mirror
./roux fetch-all                 # download every source, for an offline build
./roux clean pipewire            # remove a package's build, install tree and stamp
./roux repos                     # clone or update the MustardOS repositories
./roux image RG35XX-H            # create the workspace and build one device image
./roux release run rootfs-all    # run the release builder against the workspace
```

## Interface

- `lib/tui.py` draws every menu, checklist, prompt, settings form, log viewer and live log, for Roux's menu and the
  release builder alike. It talks to the terminal directly (raw keys and ANSI), so it needs no `dialog`, `whiptail`
  or curses.
- Shell code calls it through `lib/ui.sh` (`UI_MENU`, `UI_CHECKLIST`, `UI_INPUT`, `UI_CONFIRM`, `UI_MESSAGE`,
  `UI_TEXT_FILE`, `UI_FORM`). The screen prints to the terminal and the answer goes to standard output.
- `UI_RUN_ACTION` runs work in the background, timestamps its output into a log, and shows it live with a progress bar
  taken from percentages in the output. Ctrl+C cancels and waits for cleanup, and a failure opens the log.
- A menu session holds the terminal's alternate screen from start to finish, so moving between screens never shows
  the shell.
- The header shows `cpu`, `mem`, `disk`, `io` (time stalled on disk) and `net` in the top right. Hovering a section
  opens its details: cores and load; memory, cache and swap; space where Roux builds; disk stall averages and read and
  write rates; each network interface. The wheel scrolls. With mouse reporting on, Shift+drag selects text.
- Long log lines wrap at word boundaries instead of being cut off.
- Only characters common to monospace fonts are used: box drawing, block elements and arrows.
- Each menu remembers its last highlighted item for the session, so backing out of a screen lands on the entry that
  opened it. Positions clear when the menu quits.
- Without a terminal, or with `ROUX_TUI=plain`, the same calls fall back to numbered prompts and plain log output.

## Architectures and platforms

An architecture is a CPU target with its own toolchain and sysroot. A platform is a group of devices that share one
rootfs image today, and always belongs to one architecture.

| Architecture | Target triplet | CPU baseline | Kernel headers | Oldest kernel supported |
|---|---|---|---|---|
| aarch64 | `aarch64-roux-linux-gnu` | ARMv8-A with CRC, tuned for Cortex-A53 | 4.9.337 | 4.4 (G350 BSP) |
| x86_64 | `x86_64-roux-linux-gnu` | x86-64-v2 | 6.18.7 | 5.4 |

| Platform | Architecture | Devices |
|---|---|---|
| `h700` | aarch64 | Anbernic H700 devices |
| `a133` | aarch64 | TrimUI devices, MagicX Zero 28 and GCS-H36S |
| `vita` | aarch64 | RG Vita Pro |
| `pixel2` | aarch64 | GKD Pixel 2 |
| `g350` | aarch64 | RK G350 |
| `qemu` | x86_64 | The QEMU development target |

- Architectures live in `config/arch/<arch>.conf` and platforms in `config/platform/<platform>.conf`.
- glibc is built with `--enable-kernel` set to the oldest kernel, so one aarch64 build runs on every BSP kernel from
  4.4 (G350) through 4.9 (H700, A133), 5.10 (PIXEL2) and 6.1 (VITA).
- `lib64` is a link to `lib` on both architectures, so every library lives in `/lib` or `/usr/lib`.
- Differences between individual devices on the same platform (control files, audio routing, display settings)
  stay in the internal repository's `device` folders, which the release builder applies to each device image.

### How platform builds share work

- Without `-p`, everything builds once per architecture into `output/<arch>/`.
- With `-p <platform>`, a package that has platform patches or platform options, or depends on one that does, is a
  platform variant. It builds into `output/<arch>/platform/<platform>/` against that platform's own sysroot.
- Every other package is shared with the architecture build and is never rebuilt for the platform.
- A platform sysroot starts as a hard-linked copy of the architecture sysroot with the platform's variants laid on
  top. Files are always replaced rather than written into, so a platform can never change the shared copy.

## Toolchain

1. `linux-headers` installs the kernel's userspace headers into the sysroot. No kernel is compiled.
2. `binutils` is built for the target.
3. `gcc-initial` is a C-only compiler without a C library, enough to build glibc.
4. `glibc` is built and installed into the sysroot.
5. `gcc` is the final C and C++ compiler, built against glibc.
6. `gcc-runtime` collects `libgcc_s`, `libstdc++`, `libatomic`, `libgomp` and `libssp` for the rootfs.

- GCC 14 was chosen over 15, because GCC 15 defaults to C23, which breaks many older packages.
- GMP, MPFR and MPC are built inside the GCC tree from their own pinned sources.
- The toolchain lives in `output/<arch>/toolchain` and its sysroot in `output/<arch>/toolchain/<triplet>/sysroot`.

## Recipes

Each package is one plain-text file, `recipes/<group>/<name>.roux`, named after the package. Names are unique across
groups, so `depends` never needs a group, and Roux refuses two recipes with the same name.

| Group | Holds |
|---|---|
| `toolchain` | Kernel headers, binutils, GCC, glibc and the GCC support libraries |
| `host` | Tools that run on the build machine, such as Meson, Ninja and a native GLib |
| `base` | The Linux userland: libraries, daemons and commands such as PipeWire and BusyBox |
| `mustardos` | MustardOS itself, built from the independent internal and frontend repositories |
| `libretro` | libretro cores, built from the MustardOS extra repository |

 The format is Roux's own: simple
`key = value` settings at the top, then sections whose contents are taken exactly as written, so shell steps never
need quoting or escaping.

```text
version = 2.44
url = https://ftp.gnu.org/gnu/glibc/glibc-{version}.tar.xz
sha256 = 37f600f2bef3c5e8300147059568b2a2e40a7ad6ccc65ce942556d49429cc667
depends = gcc-initial linux-headers

[options]
--disable-werror

[options@h700]
--enable-something-for-h700

[configure]
mkdir -p "$OBJ"
cd "$OBJ"
"$SRC/configure" \
	--host="$ROUX_TARGET" \
	--prefix=/usr

[build]
make -C "$OBJ" -j"$ROUX_JOBS"
```

### Settings

| Key | Meaning |
|---|---|
| `version` | Upstream version |
| `version_from` | Take the version from an architecture setting instead, such as `ROUX_KERNEL_HEADERS` |
| `url` | Upstream URL of the source archive, or of a single file such as a header, where `{version}` and `{major}` are filled in |
| `file` | Archive name, taken from the URL when absent |
| `sha256` | Checksum of the archive |
| `sha256@<version>` | A checksum for one version, used with `version_from` |
| `kind` | `target` (default), `host`, `toolchain`, `source` (fetched only) or `meta` (dependencies only) |
| `style` | `autotools` (default), `meson`, `cmake`, `make`, or `custom` (default when a step section is present) |
| `depends` | Packages that must be built first, separated by spaces |
| `host_depends` | Host tools that must be built first |
| `extra` | `source` recipes unpacked inside this source tree, such as GMP inside GCC |
| `optimise` | `default` (`-O2`) or `speed` (`-O3`), for CPU-bound code |
| `lto` | `yes` to add link-time optimisation |
| `per_platform` | `yes` builds the package separately for every platform, even without platform options or patches, such as `vendor` |
| `strip` | `no` copies the package into a rootfs untouched at its position in the set, for example vendor blobs |
| `rootfs` | `no` for build-only packages that reach the sysroot but never a rootfs, such as `libglvnd` and `gbm-headers` |
| `sysroot` | `no` keeps a package out of the sysroot, for large runtime-only trees such as `internal` |
| `repo` | Build from `ROUX_REPO_ROOT/<repo>` instead of an archive, such as `frontend`. These always run, their own build being incremental, and are never patched |
| `hold` | Keeps the recipe at its pin through updates, with the reason |
| `upstream` | Where `./roux updates` checks for newer releases when the URL does not say: a git URL with an optional tag prefix (`https://github.com/libsdl-org/SDL_image release-2.`) or, for commit pins, the branch followed (`branch:SDL-1.2`), `release-monitoring NAME`, or `none`. Never part of the build hash |

Blank lines and lines starting with `#` are ignored in the settings. Unknown keys and sections are errors.

### Sections

| Section | Meaning |
|---|---|
| `[options]` | Arguments for configure, meson or cmake, one per line, used as written |
| `[options@<arch>]` | Arguments added only for that architecture, such as `[options@x86_64]` |
| `[options@<platform>]` | Arguments added only for that platform, such as `[options@h700]` |
| `[configure]` | Shell lines replacing the default configure step |
| `[build]` | Shell lines replacing the default build step |
| `[install]` | Shell lines replacing the default install step |
| `[post_install]` | Shell lines run after the install step |

Steps run in the build's shell, where `SRC` is the unpacked source, `OBJ` the build directory, `PKG` the install
tree, and every `ROUX_` setting and toolchain variable (`CC`, `CXX`, `AR` and so on) is available. Leading and
trailing blank lines of a section are dropped.

### Default steps

| Style | Configure | Build | Install |
|---|---|---|---|
| `autotools` | `configure --host --prefix=/usr --disable-static --enable-shared --disable-nls` and the options | `make` | `make DESTDIR=$PKG install` |
| `meson` | `meson setup` with a generated cross file, release build, no wrap downloads, and the options | `ninja` | `ninja install` into `$PKG` |
| `cmake` | `cmake -G Ninja` with a generated toolchain file, release build, and the options | `ninja` | `ninja install` into `$PKG` |
| `make` | none | `make` in the source | `make DESTDIR=$PKG PREFIX=/usr install` |
| `custom` | none | none | none |

Host tools use the same styles with the prefix `output/host/usr`.

## Maintainer tools

`tools/` holds the device boot, theme, content, rootfs and documentation tools that came from the old `tool`
repository, which Roux replaces. `tools/README.md` says where every part of it went.

## Support files

A recipe that needs files of its own, such as a build configuration, keeps them in `files/<name>/`. Steps reach the
folder as `$FILES`, and every file in it counts towards the rebuild check, so changing a configuration rebuilds the
package.

## BusyBox

- `recipes/base/busybox.roux` builds BusyBox 1.38.0 with MustardOS's own configuration in `files/busybox/busybox.config`.
- The configuration follows MustardOS conventions rather than BusyBox defaults: `uname -o` reports `MustardOS`, new
  passwords are hashed with SHA-256 (as the devices' root password already is), and PID files and ifupdown state live in `/run`.
- To add an applet, enable it in `files/busybox/busybox.config` and rebuild.

## Users

- MustardOS is a single user system. Every rootfs Roux builds keeps the `root` user with the password `root`.
- `recipes/base/base-files.roux` installs the same `passwd`, `group`, `shadow` and `shells` from `files/base-files/` on
  every platform. They follow the H700 image, which the other Buildroot platforms already matched. The root hash uses
  a fixed salt, so builds are reproducible.
- Rootfs assembly refuses to finish if `/etc/shadow` holds any other root password.

## Uniform platforms

- Every platform builds the same package set, `sets/base.list`, at the same versions. Apart from vendor files and the
  SDL2 video driver, the five assembled rootfs trees are identical, which was checked by hashing them.
- Anything a platform needs that the others do not is either vendor material (below) or a per-platform recipe that
  installs nothing elsewhere, such as `sdl2-video`. A package goes in the set only if every platform gets it.
- A set can include another with an `@name` line, as `sets/mustardos.list` includes `@base`.
- Assembly refuses a set that leaves out a package one of its members needs at run time. Build-only packages are
  exempt.

## Emulators

- `sets/emulator.list` lays Roux's emulator builds over those `internal` ships. RetroArch, PPSSPP and ScummVM build per
  platform as `<name>-<variant>` archives; LÖVE and XRoar build once for the architecture.
- XRoar is built with SDL2 only (no X11, OpenGL or GTK), as MustardOS runs no display server.
- Also built from source and replacing internal's prebuilt binaries: Flycast standalone (from libretro-flycast's pinned
  source and submodules), the four OpenBOR engine builds MustardOS keeps side by side (4432, 6412, 7142, 7530; 6412 is
  the 6412th commit, as OpenBOR numbers builds by commit count), Crisp (crisp-game-lib's SDL2 port) and a jlink-trimmed
  Zulu Java 17 runtime with Java's X11 libraries removed.
- The emulator recipes install the data their sources carry, so internal keeps only MustardOS's own files: PPSSPP's
  assets (with MustardOS's shader upscaling change as a patch), ScummVM's themes, engine data, shaders and licences,
  Mupen64Plus's data, docs and video plugin configs, and RetroArch's audio and video filters, built from its source.
- Standalone YabaSanshiro was removed; Saturn runs on the libretro cores.

## Applications

- `sets/application.list`, after the emulators, preinstalls applications whose authors gave permission. Each recipe in
  `recipes/application` lays its app out in `share/application/<Name>/` the way its own packaging script builds a muxapp:
  - `musudoku` (muSudoku) and `2048plus` (2048 Plus), LÖVE games run by Roux's shared LÖVE runtime instead of a bundled
    binary. A patch adds that fallback to muSudoku's launcher; 2048 Plus already has it.
  - `vtree` (vTree Gold), built from source against SDL2, SDL2_ttf and SDL2_image.
  - `portmaster`: the pinned PortMaster release archive, at `share/archive/muos.portmaster.zip` where `internal`
    unpacks it, plus its Applications entry.
- RetroArch, PPSSPP and ScummVM install their own Applications entries from `files/<recipe>/application`.
- The release builder's PortMaster maintenance step (`release run maintenance portmaster`) checks for a newer release,
  moves the `portmaster` recipe to it with `./roux bump portmaster`, and builds it.
- `internal` no longer carries `share/application` or the PortMaster archive. The release builder's translation step
  reads application names from Roux.

## Vendor overlays

- Each platform's vendor parts are carried, never built: GPU drivers (Mali, and PowerVR on A133), the GL and GBM front
  libraries tied to them, Rockchip RGA and MPP, the TrimUI input daemons, the Realtek Bluetooth attach tool, kernel
  modules and firmware.
- `files/vendor/<platform>/files.list` names every path, and `files/vendor/<platform>/overlay.tar.xz` holds them.
- `recipes/base/vendor.roux` unpacks the platform's overlay. It is per platform and not stripped, so the blobs land
  byte for byte. Only the current platform's overlay counts towards its rebuild check.

## Versions and source checks

- Every package is at its latest upstream release. We compare the two using release-monitoring.org, and GitHub
  release feeds settle doubtful results.
- Each source is checked by the strongest means the project offers, in this order: Buildroot's checksum when it pins
  the same release; GitHub's published digest for release assets; a checksum file published beside the download
  (kernel.org's `sha256sums.asc`, `.sha256sum` files and similar); the project's signature (FFmpeg, chrony, libevdev,
  procps-ng, FreeType, mpg123) or Sigstore bundle (Python). Projects that publish none of these (mpv, libvpx,
  libplacebo and its bundled projects, PipeWire, WirePlumber, LAME, hwdata, Mesa's `gbm.h`) are pinned to the
  checksum of the archive as downloaded.
- Major versions that rename libraries: OpenSSL 4 (`libssl.so.4`, `libcrypto.so.4`), Lua 5.5 (`liblua.so.5.5`) and
  FFmpeg 9.1. Anything prebuilt against the old names, such as the three RetroArch builds in `internal`, must be
  rebuilt against Roux's sysroot.
- Sources always come from the project itself, never Buildroot's mirror (`sources.buildroot.net`). The recipe parser
  refuses a recipe whose URL points there.
- `./roux updates [PACKAGE]...` checks each recipe against upstream and saves the result in `output/updates.json`,
  which `./roux list` and the menu show:
  - Git-hosted sources (GitHub, GitLab) are checked against the repository's release tags, read over HTTPS without
    git. Commit pins, such as the libretro cores, are checked against the repository's HEAD.
  - Other sources go through release-monitoring.org, preferring the project whose homepage matches the source.
  - New major versions are listed apart, since they may break what depends on them.
  - Sources pinned by another recipe (core submodules, Cargo crates) are skipped.
- The menu's Recipes screen lists every recipe with its version and any known update; `/` filters it. A recipe's
  screen shows its source, needs, upstream state and any hold, and can check it, update it or build it.
- `./roux bump PACKAGE` does the same from the command line.
- Package updates lists only recipes whose known update is still pending (the version checked is still the recipe's), and can
  update every non-major one in a row, then build them. `recipes.py toast` writes the corner notice to
  `workspace/var/updates.toast`. Menus show it when `UI_TOAST_ACTION` is set; F2 or a click makes `tui.py` exit 3, and
  `UI_TUI` runs the action (with `UI_TOAST_BUSY` set, so it does not nest) and reopens the same menu at the same row.
- Updating a recipe downloads the newer source into `sources/`, then rewrites `version` and `sha256` (and a core
  manifest's `commit`). The checksum is the download's own, so compare it with anything upstream publishes. A URL
  without `{version}` is left for a person to change.

## The complete userland

- C runtime: `glibc` and `gcc-runtime` are now in the set. Without them a Roux rootfs had no `libc.so.6`.
- Networking: libnl, wpa_supplicant (nl80211 and wext, WPA3, D-Bus), dhcpcd, iw, wireless-tools, iptables (legacy),
  chrony, Dropbear (one `dropbearmulti` with `dropbear`, `dbclient`, `scp` and the key tools), OpenSSH's
  `sftp-server` only, rsync, wget, macchanger. chrony replaces the stock images' unused `ntp`, because MustardOS runs
  chrony.
- Storage and system: util-linux (exactly the stock images' commands), kmod, parted, exfatprogs, libfuse3,
  fuse-exfat, dosfstools (with `mkfs.vfat` and `fsck.vfat`), jq, zip, unzip, alsa-utils, evtest, evemu, libevdev,
  hwdata.
- Fonts: DejaVu and Liberation, with fontconfig also searching `/opt/muos/share/font`, so the frontend's Noto fonts
  (CJK included) serve every program without a second copy. Only H700 had system fonts before (59MB of Noto).
- Media: FFmpeg 9.1 (shared, with `ffmpeg`, `ffprobe` and `ffplay`), mpv 0.42.0, libplacebo, libass, fribidi, dav1d,
  libvpx, libwebp, LAME (library only), mpg123, libvorbis, libogg, libtheora, speex, libdisplay-info.
- mpv draws through SDL2 like the stock builds, so one build works with mali-fbdev on H700 and A133 and KMSDRM
  elsewhere. GBM and EGL are left out because H700 and A133 have no `libgbm`.
- Rootfs assembly copies with `--remove-destination`, because util-linux and kmod install real programs where BusyBox
  has links, and a plain `cp -a` writes through a link into `/bin/busybox` itself. This was reproduced before fixing.
- Patches: eudev (a missing `linux/fs.h`), libnl (a private `ila.h`, as Roux uses 4.9 kernel headers), and
  Buildroot's unzip and zip patches. ncurses gains `libtinfo` links for util-linux. LAME 4.0's `lame` command does not
  build from the release, so only its library is built. wget is built without SSLv3, which OpenSSL 4 removed.
- A static check (`~/muOS-TempWork/brfetch/closure.py`) found every program and library in the assembled H700 rootfs
  resolves within it, apart from glibc's character-set modules, which load their helpers from their own folder, and
  the 32-bit vendor libraries.

## Python

- Every platform gets Python 3.14.10, Buildroot's version, replacing 3.11 on H700 and 3.12 elsewhere. Nothing in
  MustardOS or PortMaster imports the modules 3.13 removed (`audioop`, `crypt`, `spwd` and others).
- It has the stock images' modules: SSL, SQLite, bz2, lzma, zstd, ctypes, curses, expat, decimal and the rest.
  `readline` and `_uuid` are left out, as they were in the stock images.
- pip is pre-installed from Python's own bundled wheel and precompiled, with `pip`, `pip3` and `pip3.14` commands.
  `ensurepip` stays, so `python3 -m venv` gives every virtual environment its own pip. Virtual environments on the SD
  card keep packages off the rootfs, and are the better habit.
- Tests, IDLE, Tkinter and the `-O` and `-OO` bytecode are removed, so Python takes 45MB in a rootfs, against 64MB in
  the stock images. Cross-building uses `host-python`, which must stay the same version.
- Checked on the RG35XX-H: every module loads, pip downloads from PyPI over verified HTTPS, `venv` works, and startup
  takes 90ms.
- `ca-certificates` installs Mozilla's roots, as published by the curl project, at `/etc/ssl/certs/ca-certificates.crt`
  and `/etc/ssl/cert.pem`, so curl, OpenSSL and Python verify HTTPS without the stock image's certificates.
- `libxcrypt` provides `libcrypt.so.1`, which glibc dropped in 2.39, for the frontend's adbd and anything else
  linking `-lcrypt`.

## SDL2

- `sdl2` is stock SDL2 with KMSDRM, OpenGL ES, ALSA, PipeWire and PulseAudio, all loaded at run time. Everything
  else, the frontend included, builds against it.
- H700 uses the mali-fbdev SDL2 fork with rotation (`ROUX_SDL2_VIDEO=mali-fbdev`). `sdl2-video` builds the fork at
  its pinned commit and installs its library over stock SDL2 under the same name. On the G350 it installs nothing.
- Pixel2 and VITA use `ROUX_SDL2_VIDEO=kmsdrm-rga`: the `sdl2` recipe's SDL with the stock options and the factory
  repository's KMSDRM and RGA rotation patches (`patches/sdl2-video/pixel2` and `vita`). It links Rockchip's librga
  (`librga`, Jellyfin's mirror), and `sdl2-video` installs `librga.so.2` beside it on those two platforms only.
- The A133 has a PowerVR GPU and uses `ROUX_SDL2_VIDEO=mali`. The fork drives Mali through ION buffers and Mali
  pixmaps, and on a TUI-BRICK-PRO it hung the first-boot warning screen, leaving the boot logo up (2026-11-30). For the
  A133, `sdl2-video` builds the `sdl2` recipe's own SDL 2.32.10 source (`extra = sdl2`) with Knulli's plain MaliFB EGL
  fbdev driver (`patches/sdl2-video/a133`). Like stock muOS's A133 build, it loads EGL at run time and uses ALSA for
  audio.
- The A133 codec driver reports an unbounded sample rate, and PipeWire 1.6 can't agree a format with it. The A133
  WirePlumber configs in `internal` pin the card to S16LE, stereo, 44100 Hz. They also turn ACP off for this card only,
  as stock ran it, because ACP rewrote the codec's DAC and line-out controls. Its sink is
  `alsa_output.platform-sndcodec.playback.0.0`.
- `libglvnd` and `gbm-headers` give the sysroot what SDL2 and the frontend link against. The vendor overlay supplies
  the real `libEGL.so.1`, `libGLESv2.so.2` and `libgbm.so.1` on the device.

## Patches

Patches live beside the recipes rather than inside them, and are applied with `patch -p1` in this order:

1. `patches/<name>/*.patch`, for every build.
2. `patches/<name>/<arch>/*.patch`, only for that architecture.
3. `patches/<name>/<platform>/*.patch`, only when building with `-p` for that platform.

Within each folder they apply in name order, so a numeric prefix such as `0001-` sets the order. A platform patch
makes the package a platform variant, as described above.

## Build flow

1. Build every dependency first, detecting loops.
2. Skip the package when its stamp matches the hash of the architecture config, any platform config, the parsed
   recipe and its patches, and no dependency was built after it. Reformatting a recipe without changing its meaning
   does not cause a rebuild.
3. Fetch the source from `sources/`, the mirror, then upstream when allowed, and check its SHA256.
4. Unpack it, unpack any `extra` sources inside it, and apply its patches.
5. Configure, build and install into the package's install tree. Host tools install into `output/host/usr`, and
   toolchain parts into `output/<arch>/toolchain`.
6. Check nothing from systemd was installed, remove libtool archives, and merge the package into its sysroot, so
   later packages can build against it.

Every package logs to `output/<arch>/log/<name>.log`, and a failure shows the end of that log.

- Before scheduling, one pass marks every package that is already current, so the scheduler starts a process only for
  work that remains. Child processes share the session, so nothing is hashed twice.
- Each package is locked while it builds or is cleaned. A second Roux building the same package waits, then uses the
  result.
- Emulator recipes are tuned per platform, so they refuse to build without `-p`.

## Rootfs assembly

`roux rootfs <set>` copies the install trees of every package in `sets/<set>.list` except build-only ones, removes
headers, static libraries, pkg-config and CMake files, documentation and completions, and strips every ELF file except
kernel modules and firmware. Roux applies packages in set order, so a later recipe can replace an earlier file.
Packages with `strip = no` keep their original bytes. `roux overlay <set>` packs the result as a tarball named after the platform, or the architecture when no
platform is given.

## Source mirror

- `sources/` is the local cache, and is never committed. Releases publish every file it holds as assets on our own
  mirror.
- `ROUX_MIRROR` points at the mirror. With `ROUX_UPSTREAM=0` Roux refuses to download from anywhere else.
- `./roux mirror` prints each file with its checksum, for the mirror's index.

## Device and platform settings

- Scripts hold no device or platform values; adding a device means editing config files only.
- `config/release/image.conf`: each device's platform and rootfs partition.
- `config/release/platforms.conf`: each platform's chip, whether the Cedar video runtime ships, and its `./roux xtool`
  toolchain name and tuning.
- `config/release/device/<device>.conf` over `defaults.conf`: FAT boot files to copy, the U-Boot resource device tree,
  and the regions hashed into the integrity manifest (see `config/release/device/README.md`).
- `config/platform/<platform>.conf`: build settings, including the emulator variant (`ROUX_EMU_VARIANT`) image
  assembly keeps.
- `config/arch/<arch>.libretro`: CPU flags and settings for libretro cores. It stays out of the build hash, like the
  rest of the libretro environment.
- `config/rip.json`: what `./roux base rip` treats as rootfs labels, vendor libraries and GPU families.
- `boot/<device>/boot.json`: every file a device's boot sources need, its bootloader images and boot files.
- `ROUX_TEST_DEVICE` in `config/roux.conf`: the device `./roux test-image` builds.

## Boot and kernels

- `boot/<device>/` holds each device's kernel and bootloader sources, moved from the factory repository on
  2026-12-02 without anything Buildroot-related. `./roux boot build DEVICE` writes the parts to `workspace/boot`.
- Allwinner devices keep their vendor kernels. Roux compiles the device tree with `host-dtc`, packs the boot package
  with `dragonsecboot`, and packs the Android boot image with `tools/bootimg.py`.
- `tools/bootimg.py` unpacks and packs boot image headers 0 to 2. Every Android boot partition in `images/base`
  unpacks and repacks byte for byte.
- A boot package built this way matches the one in the device's base kit apart from the device tree: U-Boot, monitor
  and SCP are identical, and the kit's packer only zero-pads entries.
- Rockchip kernels build from source as recipes in `recipes/kernel` with `kernel_make` (out of tree, Roux's GCC 14,
  KCFLAGS turning back GCC 14's new errors into warnings):
  - `linux-rk3326`, GammaSqueeze's 5.10 GammaOS branch for the Pixel2. Its function tracer is off
    (`files/linux-rk3326/roux.config`) because binutils 2.45 will not link its mixed `__patchable_function_entries`
    sections.
  - `linux-rk3576`, unifreq's 6.1 tree for the RG VITA Pro, with the device tree added from
    `files/linux-rk3576/dts`. The vendor touch and joystick modules match its vermagic.
  - `rocknix-joypad` builds ROCKNIX's joypad modules against `linux-rk3326`.
- The kernels' certificate tools use OpenSSL's ENGINE API, which OpenSSL 4 removed, so `host-openssl3` (3.5 LTS)
  builds into its own prefix for them alone. `host-bc` gives the kernel `bc`.
- Factory's GPU packages (Mali, RGA, gbm headers) are vendor overlay material Roux already covers. Its RetroArch
  Wayland patch is not needed, since RetroArch builds without Wayland. Its FFmpeg V4L2 request patches need newer
  kernel headers than the 4.9 headers every platform shares, so they wait.

## Information and upkeep

- `./roux devices` and `./roux device DEVICE`: platform, chip, partition layout, rootfs id, boot sources, `internal`
  folder and the last image, from `config/release/image.conf`, the base kits and `boot/`.
- `./roux health`: host tools, Roux's host tools, free space, toolchains, repositories, libretro cores, base kits, boot
  sources, the last upstream check, failing packages and ccache, in about a second. It never runs git.
- `./roux disk`: sizes of everything Roux writes, measured in one parallel pass (11 seconds here, from 7.5 minutes for a
  folder-by-folder pass), and what `./roux tidy` could remove:
  - `sources`: archives no recipe names, and unfinished downloads;
  - `builds`: build trees of built packages (kernel trees stay, as modules build against them);
  - `orphans`: anything left by recipes that no longer exist;
  - `base`: base images joined into `workspace/base`, joined again when next needed.
- `./roux tidy KIND` lists and `./roux tidy KIND --yes` removes.
- Every package build appends its time, result and duration to `output/history.tsv`. `./roux history` shows the latest
  builds, `failed` the packages failing now, and `slow` the slowest.
- Each recipe's screen in the menu shows what it needs and what needs it.

## Release images

- `./roux devices` lists the devices in `config/release/image.conf`. `./roux image DEVICE...|all` builds complete
  images into `workspace/device`, `./roux verify` checks them and `./roux shrink` packs them into
  `workspace/compress` with torrents. `./roux release DEVICE...|all` does all three in one go and stops at the first
  failure, and `./roux test-image` is `./roux image RG35XX-H`. The older release builder is still reachable as
  `./roux release run ACTION...` (and `help`, `list`, `bulk`). Unknown device names stop every command before any work.
- `image` builds the way the test image did, from the Roux `mustardos` tree for each platform (base userland,
  vendor overlay, `internal`, the frontend, the emulator recipes and the libretro core recipes). It then runs
  `tools/device-image.sh` for each device:
  1. Lay in the device's own files.
  2. Install the rootfs configuration and the archives, plus the library pack and the Cedar configuration on H700
     and A133.
  3. Run depmod.
  4. Update the head's kernel, boot package, Rockchip and VITA boot files and device trees, and set its rootfs size.
  5. Sign the image.
  6. Write the ext4 rootfs directly at `ROOTFS_SIZE`, check its free space against `ROOTFS_MIN_FREE`, and assemble
     the image.
- The steps it shares with the older release builder (cores, head updates, library packs) live in
  `release/script/rootfs-tree.sh`, so both paths run the same code. Nothing in it needs root, and `verify.sh` now
  mounts with `fuse2fs` when not run as root.

## Building MustardOS from scratch

Roux is the one place MustardOS is built from. The full pipeline, in order:

1. `./roux repos` clones or fast-forwards the independent MustardOS repositories listed in `config/repos.list`
   (`frontend`, `internal`, `tool` and `language`). They stay their own projects. Roux only pulls them in, and leaves
   any checkout with uncommitted changes alone.
2. `./roux toolchain` builds the cross toolchain for the architecture.
3. `./roux rootfs <set>` builds the userland from recipes.
4. `./roux release run frontend` builds the frontend from its repository.
5. `./roux release run rootfs-all` prepares each platform rootfs image with the internal repository and cores, then
   specialises every device image onto its base image.
6. `./roux release run verify-all` and `compress-all` check and compress the release.

Until the Roux userland covers everything in the current images, step 5 starts from the platform rootfs images that
were brought into the workspace, and Roux sets can be laid over them as overlays.

### The release builder

- The builder that produces device images and compressed downloads lives in `release/`, with its
  documentation in `docs/release/`. It came from the 2612 SUPERNOVA release folder, which was left untouched.
- `./roux release ...` runs it, so `./roux release run rootfs-all` does what `./build.sh run rootfs-all` did.
- The builder's code and its data are kept apart. The data lives in the workspace.

### Cores

- Every libretro core is its own recipe in `recipes/libretro/<core>/libretro-<core>.roux`, moved from the extra
  repository's `data/core.json` on 2026-12-01. Core downloads are gone from the frontend, so the cores a device has are
  the ones its image was built with. The extra repository still hosts shaders and overlays.
- Each core is pinned to an exact upstream commit (the one extra last built) and fetched as GitHub's archive for that
  commit, checked against its recorded sha256 and the commit id embedded in the archive. Nothing runs git during a
  build.
- A core's submodules are source-only recipes in the same folder, named `<core>-<repository>`, such as
  `chailove-chaiscript`. Where one core uses the same repository at two commits, the names come from the submodule
  path instead (`chailove-libretro-common`). The core unpacks them with `extra = <recipe>@<path>`. Each core owns
  all of its sources, even one another core uses at the same commit (a shared folder was dropped on 2026-12-01 as
  likely to confuse); identical archives are still only downloaded once. The pinned commit is in each recipe's
  `version`.
- Updating a core (`./roux bump`, Package updates, or the release's refresh) reads the new commit's submodule pins
  from GitHub and updates every moved submodule recipe with it, following nested submodules through their own
  repositories, plus any non-core recipe with the same url (the standalone flycast follows libretro-flycast). Every
  archive is downloaded and checked before any recipe is written, so a failed download changes nothing. A submodule
  that upstream dropped still stops the update for review, and one upstream added is noted for a person to add.
- Submodule pins come from GitHub over git's smart HTTP protocol (a depth-1, blob-less fetch of the commit's trees,
  read in Python), not the REST API, whose 60 requests an hour ran out checking 35 cores. Pins for a commit never
  change, so they are cached in `output/gitlinks.json`; the API is only a fallback.
- `./roux sync [CORE]...` moves a core's submodule recipes to the pins of the commit it is at, for cores updated
  before updates moved submodules. The release refresh runs it over every core first.
- `hold = REASON` keeps a recipe at its pin. It is still checked and listed as held, with the reason, but no update
  moves it, including a core's submodule or follower.
- A core that follows a branch other than the repository's default needs `upstream = URL branch:NAME`, or updates
  move it to the default branch. yabasanshiro (`yabasanshiro` on libretro/yabause), yabadabadoo (`dev`), sameduck
  (`SameDuck`), sameboy (`0.16.x`), puae2021 (`2.6.1`) and mupen64plus_next (`develop`) say so.
- hatari, mgba and visualboyadvance-m build their libretro cores with CMake for the cross toolchain. hatari builds
  capsimg in (the hatari-capsimg source recipe, handed to FetchContent so nothing is downloaded) instead of loading
  a user-supplied library. The Pickles patches for libretro-ppsspp follow upstream's own fixes: the audio ring
  replaces its mutex-guarded buffer, and the frame poll uses ThreadFramePending() now that ThreadFrame() blocks.
- extra's patches moved to `patches/libretro/<core>/`, mirroring `recipes/libretro/<core>/`, so they never mix with
  the standalone emulators' `patches/ppsspp` and the like. A core's own files (its manifest) are likewise in
  `files/libretro/<core>/`. libretro recipes apply them with `patch --binary`, as
  extra did.
- Recipes use `style = libretro`: plain cross tools with `--sysroot` and no Roux compiler flags, extra's make
  argument rewrites (`CC=`, `WITH_DYNAREC=`, `HAVE_NEON=` and the like), Roux's toolchain folder on `PATH`, and
  `makefile`, `target` and `outputs` keys. Commands use Roux's own names: `aarch64-roux-linux-gnu-gcc`,
  `$ROUX_CMAKE_CROSS`, `$ROUX_JOBS` and `$ROUX_ARCH`.
- Recipes carried over from extra wrap its pre-make and post-make commands in `libretro_phase`, which runs them as
  extra's `build.sh` did: in a subshell, carrying forward only lines that start with `cd`.
- GCC 14 errors that older compilers only warned about (implicit declarations, incompatible pointers, int conversion)
  are warnings again for C in the libretro environment.
- Each core carries a manifest, `files/libretro/<core>/manifest.json`: its source, commit, outputs and its entry in
  every system it runs, with systems grouped under their namespace (`"Nintendo": {"Nintendo Game Boy Color": …}`).
  The system's own information (catalogue name, lookup, default, friendly names, BIOS, runtime
  and extras) lives once, in the manifest of the system's default core, so there is nothing to keep in step anywhere
  else. Standalone programs carry the same kind of manifest beside them, `share/emulator/<name>/manifest.json`, with
  `external` entries: Roux's PPSSPP, ScummVM and mupen64plus install theirs from `files/<recipe>/`, and internal holds
  the rest (DraStic, Azahar, OpenBOR, Pyxel, the media players and readers, ports). A program that is a system's
  default defines that system, as DraStic does for Nintendo DS.
- While a rootfs is assembled, `tools/catalogue.py` merges every installed manifest into `info/manifest/core`,
  leaves out entries whose core is not installed, moves a system's default to an installed entry when needed, leaves
  out systems with nothing installed, and
  removes the manifests it merged.
- `sets/libretro.list` names every core and is part of `mustardos`. Cores build once per architecture.
- `recipes/libretro/README.md` is the guide for adding a core. `./roux check-cores [core...]` (`tools/check-cores.py`)
  checks the layout, each core recipe, its sources, manifest, patches and set entry, and says what to fix. `rootfs`
  runs it before building any set that holds cores.
- 36 cores in earlier images were prebuilt binaries with no recorded source. Those with a findable upstream now build
  from source, pinned to the commit current on 2026-12-01. Six were renamed copies of cores already built
  (`pocketsnes`, `snes9x_next`, `mame0139`, `mame078plus`, `pcfx`, `vb`) and six have no source anywhere (Flycast
  Xtreme, Flycast VL, Morpheuscast, Ludicrous N64 2K22 Xtreme Amped, mGBA Rumble and DuckStation), so they are gone.
  The MAME core was download-only and is gone too.

### No /opt/muos/bin

- MustardOS no longer ships programs in `/opt/muos/bin`. Everything it ran from there is built by Roux and installed
  at standard paths, and scripts call those paths directly, with no fallbacks. `internal` keeps only scripts and data.
- `recipes/mustardos/tool-utils.roux` builds the `tool` repository's small programs (`fnv1a`).
- Recipes added for this: haveged, e2fsprogs, vmtouch, ttyd (with json-c, libuv and libwebsockets), fastfetch, frotz
  and sdl-jstest. The SFTP server is static, because `musftpjail` runs it in a chroot without libraries.
- libwebsockets 5.1 turns on HTTP/3 by default, which forces GnuTLS, so it is off. fastfetch's CMake `find_package(Lua)`
  hung under the cross toolchain, so Lua is off for it.

### Emulator recipes

The emulator set includes LÖVE 11.5. `./roux -a <arch> build love` builds the runtime and its dependencies for the target.
Applications can invoke `/usr/bin/love` or use the existing `/opt/muos/share/runtime/love/love` symlink.

- `recipes/emulator/` builds the emulators that `internal` ships, from pinned, checksummed releases rather than moving
  branches: RetroArch 1.22.2, PPSSPP 1.20.4, ScummVM 2026.4.0, Mupen64Plus 2.6.0 (core, console and the SDL audio,
  SDL input, RSP HLE, Glide64mk2 and Rice plugins) and GLideN64 at its latest commit.
- RetroArch, PPSSPP and ScummVM are per platform. Each platform config names its variant and CPU (`ROUX_EMU_VARIANT`,
  `ROUX_EMU_TUNE`: H700 `rg`, A133 `tui`, G350 and PIXEL2 `rk`, VITA `vita`), and the recipes install the files the way
  `internal` ships them: `retroarch-<variant>`, `PPSSPP-<variant>.tar.gz` and `scummvm-<variant>.tar.gz`, each with the
  `.md5` of the bare binary. Mupen64Plus and GLideN64 build once, as `internal` ships one set.
- `sets/emulator.list` includes the base set, and `sets/mustardos.list` lays it over `internal`, so a Roux rootfs gets
  emulators built against its own libraries. The release builder's emulator pruning keeps one variant per device.
- Emulators link GL through libglvnd and never the vendor blobs. H700 and A133 RetroArch builds have no KMS driver,
  as before, because they have no GBM.
- Patches: RetroArch's Ozone scale and MustardOS menu (all platforms), PWM rumble (G350 and PIXEL2), and an FFmpeg 8
  fix for its recording driver (master's `avcodec_get_supported_config()` helpers). PPSSPP's link patch for every
  platform and its A133 PowerVR workarounds. A ScummVM 2026.4.0 DLC dialog type fix. Mupen64Plus's console PIF fix and
  Rice aspect ratio patch.
- PPSSPP uses Roux's FFmpeg 9.1, because its release archive has no prebuilt arm64 FFmpeg.
- Every per-platform build now has its own sysroot (`platform/<p>/sysroot/<name>`). They used to share one, which
  each build deleted and recreated as it started. Roux overlays only the platform dependencies of the current recipe,
  in dependency order. Packages with `sysroot = no`, such as `vendor`, are left out of it.
- The per-platform record (`platform/<p>/variants`) can list a package twice, as parallel builds append to it. Lookups
  take the first entry. Before that fix, a doubled entry made `sdl2-video` look shared on G350, and three builds of it
  collided.
- All four variants (`rg`, `tui`, `rk`, `vita`) built, and every emulator resolved every library in its
  platform's rootfs. RetroArch links `libEGL.so.1` and `libGLESv2.so.2` everywhere, plus `libgbm.so.1` and `libdrm.so.2`
  on the Rockchip platforms, as the shipped builds did.

### Emulator toolchains

- `./roux xtool [DIR]` writes the environments the `tool` repository's emulator build scripts source through
  `XTOOL`: `h700-muos-cc.sh`, `a133p-muos-cc.sh` and `rk3326-muos-cc.sh`, each with a CMake toolchain file. They map to
  the H700, A133 and G350 platforms, tuned for the Cortex-A53, A53 and A35.
- Each gets a fresh sysroot (hard links to the shared sysroot plus the platform's own packages, including its vendor
  files and SDL2 video driver) and compiler wrappers that add `--sysroot`, so builds that ignore `CFLAGS` still link
  the right libraries.
- GL links through libglvnd's `libEGL.so.1` and `libGLESv2.so.2`, which resolve to the vendor libraries at run time.
  Rockchip's Mali blob has a symbol table that binutils 2.45 rejects, so it cannot be linked directly.
- GBM follows the hardware. H700 and A133 have no libgbm, so their sysroots have no `gbm.pc`, and builds such as
  RetroArch leave their KMS driver out, as the shipped builds did. RK3326 links a stub `libgbm.so.1` built from Mesa's
  `gbm.h`, and the vendor library loads at run time.
- The frontend recipe records the sysroot's library names. When they change, it relinks every frontend program and
  the externally built `muadb` and `umtprd`, because make cannot see that change. Without this, `muxreader` and
  `muadb` kept linking `libcrypto.so.3` after the move to OpenSSL 4.

### MustardOS recipes

- `recipes/mustardos/frontend.roux` builds the frontend repository with the Roux toolchain and sysroot through its
  own `build.sh` (`XTOOL` pointing at `output/<arch>`, `XDIR=toolchain`), and installs `bin/` as `/opt/muos/frontend`.
  The device type comes from `ROUX_FRONTEND_DEVICE` in the architecture config.
- The frontend's external libraries now record the compiler in their build stamps, so changing toolchain rebuilds
  them rather than linking ones built by another.
- `./roux release` builds the frontend with the Roux toolchain too, by passing `MUOS_TOOLCHAIN_ROOT` and
  `XDIR=toolchain` to the builder. `ROUX_RELEASE_TOOLCHAIN=builder` in `config/roux.conf` or the environment goes back
  to the toolchain in `config/local/builder.conf`.
- The frontend needs `libxcrypt` (adbd links `-lcrypt`) and the build-only `vulkan-headers` (the stage library's
  Vulkan renderer). Its MuPDF is built with link-time optimisation, so the `gcc` recipe links GCC's LTO plugin into
  `toolchain/lib/bfd-plugins`, where `ar` and `ranlib` look for it. Without that link, archives of LTO objects have an
  empty symbol index and fail to link.
- Every executable in the Roux-built frontend was checked against the H700 image's libraries: each
  symbol resolves, so it runs on the stock userland as well as a Roux one.
- `recipes/mustardos/internal.roux` lays the internal repository into `/opt/muos` as the release builder does.
- `sets/mustardos.list` is the base set plus both, for a complete MustardOS rootfs.

### Settings

- `config/release/` holds the release's project settings and is committed: `release.conf` (version and codename),
  `image.conf` (each device's platform and rootfs partition) and `tracker.txt` (torrent trackers).
- `config/local/` holds personal settings and is never committed: `builder.conf` (repository and toolchain
  locations) and the upload credentials `gofile.conf` and `mega.conf`.
- `config/settings.conf` holds the image settings, each documented with its default. A value can be set for one
  platform with a `_<PLATFORM>` suffix where the file says so, for this machine in `config/local/settings.conf`, or for
  one run in the environment, in that order of priority:
  - `ROOTFS_SIZE`: rootfs partition size in MiB, 4096 by default.
  - `ROOTFS_MIN_FREE`: free MiB every finished rootfs must keep for later updates, 512 by default.
  - `COMPRESS_LEVEL`: xz level for compressed images. The builder menu's saved value overrides it.
  - `RELEASE_ASSET_LIMIT`: largest compressed image allowed, under GitHub's 2GiB.

### Rootfs size

- Every base image was laid out with an 8GiB rootfs, followed by a small ROMS partition that MustardOS grows to fill
  the card on first boot.
- The release builder now sets the size per build: `image.py resize` rewrites the head's partition table (rootfs end,
  ROMS position, disk end, protective MBR and checksums), and the stage rootfs is grown with `resize2fs` before
  content goes in, or shrunk after specialisation. Shrinking uses `resize2fs -f`, because its minimum estimate is far
  too high on these filesystems (4.6GiB for 3.2GiB of data). A read-only `e2fsck` must pass afterwards or the build
  stops, and a test shrink matched every file of the original.
- MustardOS ships full images only. The `.muxupd` update builder (`release/update.sh` and the `update` action) was
  removed on 2026-12-01.

### The workspace

- `workspace/` holds the release data and output, all in lowercase without leading dots: `base` (device base images),
  `user` (the shared userdata image), `rootfs` (platform rootfs images such as `h700.img`),
  `var` (the build identifier), and the builder's output in `device`, `compress`,
  `torrent` and `log`.
- Image and release commands create the workspace on demand. The older release builder creates missing platform rootfs images from the Roux `mustardos` tree when building images.

## Repository size

Roux must stay a normal GitHub repository without Git LFS, which means no file over GitHub's 100MB limit.

- The build logic, recipes, patches, sets, configuration and documentation are small text files.
- The device base images and the shared userdata image are committed compressed with `xz -9e` in `images/base/` and
  `images/user/`. Most of each 156MiB base image is unused space, so they compress to between 4MiB and 11.3MiB each,
  about 174MiB for all twenty devices. They are compressed single-threaded so the same image always produces the same
  file.
- Source archives (`sources/`), build output (`output/`), the release workspace (`workspace/`) and local settings
  (`config/local.conf` and the contents of `config/local/`) are never committed. Rootfs images, cores and downloads
  live in the workspace or on the mirror.
- Folders that are part of the structure but start empty, such as `patches/` and `config/local/`, hold an empty
  `.gitkeep` so they exist in every checkout.

### Base and userdata images

- Each device's base image is a kit in `images/base/<device>/`: `layout.json` holds the partition table exactly
  (every GPT field, GUID and name), `loader.img.xz` the bootloader area before the first partition, any other raw
  region its own `gap-<offset>.img.xz`, and each partition before the rootfs its own `<number>-<name>.img.xz`. The
  rootfs and userdata partitions are only described, as Roux builds the one and `images/user/userdata.img.xz` is
  the other. `tools/basekit.py` splits and joins kits; joining regenerates the GPT and its checksums from
  `layout.json`. The twenty kits made from the earlier single images (2026-12-01) join back byte for byte, which
  `layout.json` records as `head_sha256`.
- Changing one partition never touches the others: `./roux base unpack DEVICE` writes every part as a plain file in
  `workspace/base-edit/<device>/`, and `./roux base pack DEVICE` recompresses only the parts that changed and checks
  that the kit still joins. Changing a partition's size or place is an edit to `layout.json`; join refuses
  overlapping partitions and parts larger than their partition.
- `./roux base rip DEVICE SRC [ROOTFS]` starts a new device from its stock card or a full disk image:
  - It reads the partition table (GPT or MBR), names what each partition holds, and finds the rootfs by its name,
    by the `root=` the boot files ask for, or as the only Linux filesystem.
  - It turns everything before the rootfs into a kit. An MBR card is converted to GPT when sectors 1 to 33 are free
    (they are on Rockchip and Allwinner cards, whose loaders start later): the FAT partition becomes `BOOT`, the
    rootfs `rootfs`, and a 4MiB `ROMS` partition follows it when the stock card ends with its rootfs. The protective
    MBR keeps the original boot code, the formerly active partition gets the legacy BIOS bootable attribute, and the
    GUIDs come from the MBR's disk signature, so the same card always gives the same kit. Only if those sectors hold
    data does the kit stay MBR, which `image.py` also handles.
  - It reads the stock rootfs (ext4 or squashfs) without mounting it, keeps the kernel modules, firmware, vendor GPU
    and video libraries, and the `/etc` files that matter, and lists every module a stock script loads.
  - It writes `workspace/rip/<device>/report.txt`: the boot files and their settings, the kernel and device trees,
    how the bootloader finds the rootfs, the kernel modules, GPU, vendor libraries and architecture.
  - When the stock boot files find the rootfs by `root=UUID=` or `root=LABEL=`, the kit's `layout.json` records it as
    `rootfs_filesystem`, and `tools/device-image.sh` makes that device's ext4 rootfs with the same UUID or label, so
    the stock bootloader boots MustardOS unchanged. `root=PARTUUID=` on a GPT card sets the rootfs partition's GUID
    instead; an MBR partition id cannot survive the move to GPT, so the report says to change the boot files.
  - A card the user cannot read is opened with a temporary ACL through `ROUX_SUDO` (default `sudo`), removed again
    once copied. Copies are sparse, and the large ones are deleted after analysis.
  - Parts over GitHub's 100MB limit are reported, to trim with `base unpack` and `base pack`.
- `./roux base new DEVICE IMAGE [ROOTFS]` makes a kit from a full image without the rootfs analysis.
- Before the release builder runs, Roux joins any kit whose files changed into `workspace/base/<device>.img`, and
  unpacks the userdata image, recording what it did in `workspace/var/images.sha256`. The builder writes boot files
  into those workspace copies only, so builds never change tracked files.

## Optional packages

`./roux package NAME` builds a root-relative runtime tarball for installation on an existing MustardOS system.
Recipes in `recipes/custom/` take priority over built-in recipes with the same filename. Packaging uses the same
runtime pruning and stripping rules as rootfs assembly. See the optional package instructions in README.md.

## Performance

Every choice below was measured, on the workstation for build speed and on an RG35XX-H (H700, Cortex-A53 at
1.8GHz) for the built system.

### Build speed

| Measure | Before | After |
|---|---|---|
| `./roux list` | 0.94s | 0.18s |
| `./roux build toolchain` with nothing to do | 1.5s | 0.12s |
| `./roux rootfs audio` with nothing to do | 60s | 3.8s |
| Clean build of the 12 audio packages | 156s | 111s (parallel), 42s (parallel with a warm ccache) |

- Recipes are parsed once per run into `output/<arch>/.recipes/`, and only recipes that changed are parsed again.
  Loading a recipe is then a file read. Before this, a single no-op build started Python over 700 times.
- Within a run, a package confirmed up to date is not checked again, however many packages depend on it.
- `lib/schedule.py` builds independent packages side by side, `ROUX_PARALLEL` at a time (default 4), each still using
  every core for its own `make` or `ninja`. Configure steps run on one core, which is where most of the gain comes from.
- ccache (`ROUX_CCACHE=auto`) wraps the cross compiler for autotools, meson and cmake builds, with its cache in
  `output/ccache`. It makes rebuilds after a patch or flag change about three times faster.
- Rebuild checks hash the parsed recipe, so formatting changes and moving a recipe between groups never rebuild.

### Runtime

Lua (an interpreter benchmark) and zlib (24MiB of mixed binaries and text) were built six ways and run three times
each, twice over, with the CPU held at full speed. Best times:

| Flags | Lua | gzip | gunzip |
|---|---|---|---|
| `-O2`, ARMv8-A | 1,510ms | 2,989ms | 269ms |
| `-O3` | 1,440ms (-5%) | 2,850ms (-5%) | 269ms |
| `-O2`, ARMv8-A with CRC | 1,510ms | 2,960ms (-1%) | 240ms (-11%) |
| `-O2` with link-time optimisation | 1,399ms (-7%) | 3,000ms | 269ms |
| `-O2 -fno-plt` | 1,529ms | 2,989ms | 279ms |
| `-Os` | 1,630ms (+8%) | 3,049ms (+2%) | 309ms (+15%) |

What Roux does with this:

- The aarch64 baseline is `-O2 -march=armv8-a+crc -mtune=cortex-a53`. zlib and others use the CRC32 instructions for
  checksums. They are optional on the Cortex-A53 and A35, but every MustardOS device reports `crc32` in
  `/proc/cpuinfo` (confirmed by the user on 2026-11-28 across H700, A133, RK3326 and RK3576), so the baseline is safe on
  every platform. A future device without them would need its own architecture config, as a binary built this way
  stops there with an illegal instruction.
- `optimise = speed` in a recipe builds it with `-O3`, and `lto = yes` adds link-time optimisation. They are for
  CPU-bound code (interpreters, codecs, compression), because they make code about 5% larger and link-time optimisation
  breaks some packages. Lua uses both and zlib uses `-O3`.
- `-Os` is slower everywhere on these chips, so size is never traded for speed this way.
- Programs link with `-Wl,-O1 -Wl,--as-needed`, so they only load the libraries they use.
- Lazy symbol binding stays. Binding everything at start made `wpctl` start in 13.95ms instead of 12.15ms.
- Binaries are stripped when a rootfs is assembled.

## Cross-compiling notes

- Tools a build runs, such as `glib-compile-resources`, must be native. Roux builds them as host recipes and names
  them in each meson cross file's `[binaries]` section, which is where Meson looks first.
- Options may use `$` variables such as `$ROUX_HOST`, which are filled in when the step runs. Each option line stays
  one argument even when it contains spaces or quotes.
- Host tools get a run path to `output/host/usr/lib`, so they find their own libraries without extra environment.
- `host-tools` builds what Roux runs itself: `curl`, `zip`, `unzip`, `rsync`, `patch`, `pkg-config`, `m4`, `bison`,
  `flex`, `gawk`, `e2fsprogs`, `mtools`, `fakeroot`, Meson, Ninja, `gperf`, `file` and Python. Every command that builds
  or writes images builds it first, and `output/host/usr/bin` comes first on `PATH`.
- The host still bootstraps them: a compiler, `make`, `perl`, `python3`, `awk`, `patch`, `tar` and its compressors, and
  `curl` for the first downloads, including curl's own source.
- `host-zip` and `host-unzip` reuse the target patches through symlinked patch folders.
- BusyBox `tar` on the devices has no `-z`, so device-side scripts unpack with `gzip -dc | tar -xf -`.

## Plan

1. Toolchain and the audio stack (zlib, libffi, PCRE2, expat, GLib, Lua, alsa-lib, D-Bus, eudev, libsndfile,
   PipeWire 1.6.6, WirePlumber 0.5.14), laid over the H700 rootfs and tested on the RG35XX-H. Done: playback reached
   the H700 codec with the same sinks and volumes as stock.
2. BusyBox with MustardOS's own config in the repository, so applets such as `stat` are the same on every platform.
   Done: BusyBox 1.38.0 with the devices' 289 applets plus `stat`, tested on the RG35XX-H.
3. A full inventory of the five current rootfs images, mapped to source packages and versions.
4. Recipes for the common userland, then the per-platform vendor overlays.
5. A complete Roux rootfs for one platform, booted through the existing base images and release builder.
6. The remaining platforms and x86_64.

## Cookbooks

- A cookbook file has up to three parts: packages (with `@set` and `-package` lines), `[capability]` and `[prune]`.
  `ROUX_SET_EXPAND` reads only the packages, and `lib/cookbook.py apply` handles the other two while the rootfs is
  assembled, before the core catalogue is built, so pruned emulators' systems never reach it.
- Capabilities are written to `/opt/muos/capability/<name>` as 0 or 1. A missing file means available, so builds
  without a capability section are unchanged. The names are network, bluetooth, hdmi, portmaster, theme,
  application, external and retroarch.
- internal reads them with `CAPABLE name`, and `GET_VAR device board/{network,bluetooth,hdmi,portmaster}` returns 0
  when the capability is off, so every script that already checks the board flag follows. The frontend reads them
  with `capable()` (`common/config/capability.c`); `load_device` masks the same four board flags, `load_config`
  fixes the theme to MustardOS, and `muxfrontend` refuses to dispatch modules for a missing capability.
- What each capability switches off:
  - network, bluetooth, hdmi, portmaster: the board flags, so their services, menus and device settings follow;
    Bluetooth start-up and the HDMI audio sink also check directly.
  - theme: the theme picker, theme downloads, alternates and random themes; `package/theme.sh` and `.muxthm`/`.muxalt`
    archives are refused.
  - application: apps on storage cards are not listed, and `.muxapp`/`.muxzip` archives are refused by both the
    archive manager and `extract.sh`; only `/opt/muos/share/application` is used.
  - external: PICO-8 archives are refused; standalone emulators are left out by the cookbook.
  - retroarch: the RetroArch runtime disappears from the core database, content assigned to it runs under Pickles,
    and its settings, backup and per-content options are hidden.
- The catalogue leaves out an external entry whose `ext-<launcher>` is not in the rootfs, so pruning a launcher
  removes its menu entry.

- A cookbook is a set in `cookbooks/` that `lib/cookbook.py` writes: the fixed lines of `sets/mustardos.list` (`@base`, tool-utils, internal, frontend) plus the chosen members of `sets/emulator.list`, `sets/application.list` and `sets/libretro.list`.
- Picks are closed over their recipes' `depends` within those three groups, so a core that runs on another package (libretro-freej2me on zulu) brings it along.
- `ROUX_SET_FILE` looks in `sets/` then `cookbooks/`, so everything that takes a set takes a cookbook, and `./roux image --cookbook NAME` builds `rootfs NAME` instead of `rootfs mustardos`.
- Emulator recipes install their own menu manifests (`files/<recipe>/manifest*.json`), so a cookbook without them leaves their systems out. OpenBOR's four builds each install `manifest-<build>.json` with their own entry; openbor-6412 holds the system definition.
- When a system's defining core is not installed, `tools/catalogue.py` takes the definition from Roux's `files/` and falls back to an installed default.
