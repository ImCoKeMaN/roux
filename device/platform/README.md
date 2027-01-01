# Platform settings

One folder per chip family, shared by its devices:

- `platform.conf` sets how its packages build.
- `settings.json` holds hardware settings its devices share, when there are any.

In `platform.conf`:

- Changing a `ROUX_` line rebuilds the platform's own packages. `PLATFORM_`
  lines never do.
- A device can set its own `PLATFORM_VULKAN`, when its GPU driver differs.

| Setting               | What it sets                                    |
| --------------------- | ----------------------------------------------- |
| `ROUX_ARCH`           | Architecture, from `config/arch/`               |
| `ROUX_SDL_VIDEO`      | SDL video driver, `kmsdrm` when unset. `fbdev`  |
|                       | draws without a graphics chip                   |
| `ROUX_EMU_VARIANT`    | Emulator name ending, such as `rg`              |
| `ROUX_EMU_TUNE`       | CPU the emulators are tuned for                 |
| `PLATFORM_CHIP`       | Chip name shown in lists                        |
| `PLATFORM_VULKAN`     | `yes` or `no`, by the vendor GPU driver         |
| `PLATFORM_CEDAR`      | `yes` to ship the Allwinner Cedar video runtime |
| `PLATFORM_LIB32`      | `yes` for 32-bit libraries, `mugl` for GLES too |
| `PLATFORM_PACK`       | Pack compression: `lz4`, `zstd` or `gzip`       |
| `PLATFORM_XTOOL`      | Name of the toolchain `./roux xtool` writes     |
| `PLATFORM_XTOOL_TUNE` | CPU that toolchain is tuned for                 |
