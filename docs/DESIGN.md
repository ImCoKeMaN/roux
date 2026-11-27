# Roux design

## Goals

- Build the whole MustardOS userland from source with one tool that MustardOS owns.
- Give every platform the same package versions, so H700, A133, VITA, PIXEL2, G350 and x86_64 behave alike.
- Never depend on an upstream site at build time. Sources come from our own mirror and are checked by SHA256.
- Never include systemd.
- Keep the system small. A package is only in a rootfs when something MustardOS ships needs it.
- Let tinkerers build their own rootfs and drop it into the existing base images and release builder.

## What Roux does not build

- Kernels, kernel modules and boot files. Every device keeps its original stock BSP kernel with MustardOS's own
  changes, such as overclocking. Roux only installs kernel headers, so glibc and userspace can be compiled.
- The MustardOS frontend, internal scripts, emulators and cores. These keep their own repositories and are laid
  over the Roux rootfs by the release builder, exactly as today.
- Vendor GPU userspace (Mali, PowerVR, Rockchip RGA and MPP). These are binary blobs that match each BSP kernel and
  are carried per platform as overlays.

## systemd

systemd is never part of MustardOS, at any stage. Roux refuses a recipe that is named for systemd or depends on it,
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
./roux workspace-init FOLDER     # copy release data from an existing release folder
./roux release run rootfs-all    # run the release builder against the workspace
```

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
6. `gcc-runtime` collects `libgcc_s`, `libstdc++`, `libatomic` and `libgomp` for the rootfs.

GCC 14 was chosen over 15, because GCC 15 defaults to C23, which breaks many older packages. GMP, MPFR and MPC are
built inside the GCC tree from their own pinned sources. The toolchain lives in `output/<arch>/toolchain` and its
sysroot in `output/<arch>/toolchain/<triplet>/sysroot`.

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
| `url` | Upstream URL of the source archive, where `{version}` and `{major}` are filled in |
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
| `notes` | Free text for maintainers |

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

## Support files

A recipe that needs files of its own, such as a build configuration, keeps them in `files/<name>/`. Steps reach the
folder as `$FILES`, and every file in it counts towards the rebuild check, so changing a configuration rebuilds the
package.

## BusyBox

- `recipes/base/busybox.roux` builds BusyBox 1.38.0 with MustardOS's own configuration in `files/busybox/busybox.config`.
- The configuration started from BusyBox's defaults and was cut down to exactly the 289 applets the 1.36.1 build on
  the devices provided, plus `stat`, so nothing the system relies on is lost.
- `stat` is enabled with its `-c` format option, because `tegridy.sh`, the dashboard status script and the RetroArch
  save import task call `stat -c`, which failed silently on the old build.
- `tar` reads gzip, bzip2, xz and lzma archives directly, so `tar -xzf` works on the devices.
- The configuration follows MustardOS conventions rather than BusyBox defaults: `uname -o` reports `MustardOS`, new
  passwords are hashed with SHA-256 (as the devices' root password already is), and PID files and ifupdown state live
  in `/run`.
- To add an applet, enable it in `files/busybox/busybox.config` and rebuild.

## Users

MustardOS is a single-user system. Every rootfs Roux builds keeps the `root` user with the password `root`.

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

## Rootfs assembly

`roux rootfs <set>` copies the install trees of every package in `sets/<set>.list`, removes headers, static
libraries, pkg-config and CMake files, documentation and completions, and strips every ELF file except kernel modules
and firmware. `roux overlay <set>` packs the result as a tarball named after the platform, or the architecture when no
platform is given.

## Source mirror

- `sources/` is the local cache, and is never committed. Releases publish every file it holds as assets on our own
  mirror.
- `ROUX_MIRROR` points at the mirror. With `ROUX_UPSTREAM=0` Roux refuses to download from anywhere else.
- `./roux mirror` prints each file with its checksum, for the mirror's index.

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
6. `./roux release run verify-all`, `compress-all` and `update` check, compress and package the release.

Until the Roux userland covers everything in the current images, step 5 starts from the platform rootfs images that
were brought into the workspace, and Roux sets can be laid over them as overlays.

### The release builder

- The builder that produces device images, compressed downloads and update packages lives in `release/`, with its
  documentation in `docs/release/`. It came from the 2612 SUPERNOVA release folder, which was left untouched.
- `./roux release ...` runs it, so `./roux release run rootfs-all` does what `./build.sh run rootfs-all` did.
- The builder's code and its data are kept apart. The data lives in the workspace.

### Settings

- `config/release/` holds the release's project settings and is committed: `release.conf` (version and codename),
  `image.conf` (each device's platform and rootfs partition), `core-download-only` (cores left out of the images) and
  `tracker.txt` (torrent trackers).
- `config/local/` holds personal settings and is never committed: `builder.conf` (repository, signing and toolchain
  locations) and the upload credentials `gofile.conf` and `mega.conf`.
- `release/update.sh` is the script an update runs on the device. Each `update` action copies it into the payload.

### The workspace

- `workspace/` holds the release data and output, all in lowercase without leading dots: `base` (device base images),
  `user` (the shared userdata image), `rootfs` (platform rootfs images such as `h700.img`), `core` (the core cache),
  `update` (the update payload), `var` (the build identifier), and the builder's output in `device`, `compress`,
  `torrent` and `log`.
- `./roux workspace-init <folder>` fills it from an existing release folder, reading that folder only. It accepts the
  older layout with `.var`, `.rootfs`, `DEVICE` and similar names, and moves settings into `config/release` and
  `config/local` when those are empty. Copies are reflinks on btrfs and similar filesystems, so they are instant and
  share disk space until changed.
- The workspace is never committed. `ROUX_WORKSPACE` can point it elsewhere.
- Roux warns when `config/local/builder.conf` names a different repository folder from `ROUX_REPO_ROOT`.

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

- Before the release builder runs, and at `workspace-init`, Roux unpacks any image in `images/` whose workspace copy
  is missing or whose committed file has changed. Images are unpacked sparse, so the unused space takes no disk, and
  what was unpacked is recorded in `workspace/var/images.sha256`. Unpacking all twenty-one takes about 13 seconds.
- The builder writes boot files into the workspace copies on every run, never into the committed ones, so builds never
  change tracked files.
- `./roux images-export [name|all]` packs the workspace images back into `images/` when a base image is meant to
  change, and warns if one ever reaches 100MB.

## Optional packages

Packages outside a platform's set can be built and packed on their own, for users who want extra tools without
rebuilding the rootfs. The packing format is still to be decided.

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
  checksums. They are mandatory on the Cortex-A55 (RK3566) and present on the H700, which reports `crc32` in
  `/proc/cpuinfo`. They are optional on the Cortex-A53 and A35, so A133 and RK3326 devices must be checked the same way
  before a Roux rootfs ships for them. Without them, a binary built this way stops with an illegal instruction.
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
