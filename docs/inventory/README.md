# Rootfs inventory

An inventory of the five MustardOS 2612 platform rootfs images, taken on 2026-11-27 from the Roux workspace after
the unused library and command removals. It is the starting point for the Roux `base` recipes.

- `packages.tsv` lists every source package found, with its category, its size on each platform in KiB (`-` when
  absent), the libraries and commands it provides, and the library versions seen on each platform.
- `unmapped.tsv` lists what could not be matched to a package, by folder.
- `tools/collect.py` reads an image's files and ELF details, and `tools/inventory.py` maps them to packages with an
  ordered table of library, command and path rules. Run them again to check a Roux-built rootfs the same way.

`/opt/muos` is MustardOS itself and is left out. `/lib/modules` and `/lib/firmware` belong to each device's BSP.

## Totals

| Platform | Files | ELF files | Mapped | Unmapped |
|---|---|---|---|---|
| H700 | 10,246 | 1,662 | 578MiB | under 1MiB |
| A133 | 9,338 | 1,735 | 653MiB | under 1MiB |
| VITA | 4,920 | 946 | 349MiB | under 1MiB |
| PIXEL2 | 8,422 | 1,576 | 461MiB | 1MiB |
| G350 | 9,037 | 1,645 | 547MiB | under 1MiB |

243 packages were found: 221 base userland, 8 vendor, 3 MustardOS, 4 developer tools and 7 to remove. Only 98 of the
221 base packages are on all five platforms. VITA is the most different: it lacks about 60 packages the others share,
and is the only one with OpenSSH, GStreamer, Wayland, dnsmasq and ifupdown.

## Largest base packages

| Package | Largest size | Platforms |
|---|---|---|
| ICU | 103MiB | H700, A133, PIXEL2, G350 |
| FFmpeg | 71MiB | all |
| Python 3 | 64MiB | all |
| Fonts | 63MiB | all |
| glibc | 24MiB | all |
| PipeWire | 14MiB | all |
| Vim | 14MiB | H700, A133, PIXEL2, G350 |
| OpenSSL | 13MiB | all |
| udev | 11MiB | all |
| file (libmagic) | 8MiB | all |

ICU's size comes mostly from carrying two generations (70 and 73), and FFmpeg's from carrying two or three
(4.4, 6.1 and 7.1) side by side.

## Versions differ almost everywhere

| Package | H700 | A133 | VITA | PIXEL2 | G350 |
|---|---|---|---|---|---|
| SDL2 | 2.28.5 | (see note) | 2.32.8 | 2.32.8 | 2.30.12 |
| FFmpeg (libavcodec) | 58 | 58, 60 | 58, 61 | 61 | 58, 61 |
| Python | 3.11 | 3.12 | 3.12 | 3.12 | 3.12 |
| PipeWire | 1.0.4 | (see note) | 1.4.6 | 1.4.6 | 1.2.7 |
| WirePlumber | 0.4 | 0.4, 0.5.5 | 0.5.10 | 0.5.10 | 0.4, 0.5.8 |
| zstd | 1.5.5 | (see note) | 1.5.7 | 1.5.7 | 1.5.6 |
| libpng | 1.6.43 | (see note) | 1.6.47 | 1.6.47 | 1.6.44 |
| xz | 5.4.5 | (see note) | 5.6.3 | 5.6.3 | 5.6.3 |
| OpenAL | 1.22.0 | 1.22.0 | 1.24.2 | 1.24.2 | 1.23.1 |
| SDL2_mixer | 2.6.3 | 2.8.0 | 2.8.1 | 2.8.1 | 2.8.0 |
| SDL2_ttf | 2.22.0 | 2.22.0 | 2.24.0 | 2.24.0 | 2.22.0 |
| libdrm | 2.4.125 | 2.4.125 | 2.4.124 | 2.4.124 | 2.4.124 |

A133's libraries were copied over their versioned names on 2025-10-09, so most of its versions cannot be read from
file names. They are present.

## To remove

| Package | Where | Why |
|---|---|---|
| systemd (`libsystemd.so.0`) | H700, A133 | Never allowed. On H700 it is used by procps-ng's `libproc2` and an old `libpulsecommon-13.99`, both of which Roux builds without it |
| Old muOS frontend libraries | G350 (32MiB), A133 | `libmuxcom`, `libmuxmod`, `libui`, `liblookup` and Noto Sans fonts packed as `.so` files, used by nothing |
| Batocera `/usr/lib/libretro` | G350 (3.6MiB) | Old Batocera cores outside MustardOS's core folder |
| PulseAudio leftovers | H700, A133, PIXEL2, G350 | `abxtest`, `qpaeq` and an old `libpulsecommon-13.99`. The PulseAudio client libraries still in use are kept |
| AppArmor, Samba NSS modules | H700, A133 | Nothing in MustardOS uses them |
| Documentation | all | Man pages, metainfo and similar |

## Vendor and MustardOS parts

- Vendor, carried per platform rather than built: Mali GPU drivers, PowerVR (A133), Rockchip RGA and MPP (VITA,
  PIXEL2, G350), the TrimUI input daemons (A133), the Realtek Bluetooth attach tool, the GL and GBM front libraries
  tied to those drivers, kernel modules and firmware.
- MustardOS parts found outside `/opt/muos`: small tools in `/usr/bin` (`batteryplus`, `gpu-boost`, `idlewatcher`,
  `setalpha` and others), RetroArch on H700, A133 and PIXEL2, OpenBOR on PIXEL2, and the Zulu Java runtime in
  `/opt/zulu`. These belong in the `mustardos` recipe group.
- Developer tools on the target: binutils (`ar`, `as`, `ld`, `objdump`, `readelf`, `strip` and their libraries),
  elfutils, and Tcl with Expect on H700. These can leave the base set.

## What this means for Roux

- Every platform should get one base set at one version per package, removing the second and third generations of
  ICU, FFmpeg, WirePlumber and SDL that the images carry today.
- The 32-bit userland on H700 and A133 (`lib32`) serves 32-bit ports and needs its own decision: an armhf build of the
  same base set, or a smaller port baseline.
- Packages present on only some platforms need a keep or drop decision each, so the result is uniform. The list is
  the rows of `packages.tsv` with `-` in some platform columns.
