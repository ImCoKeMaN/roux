# Boot sources

Each device's kernel and bootloader parts, moved from the factory repository on 2026-12-02.

```sh
./roux boot list                 # devices and what each builds
./roux boot build rg35xx-h       # into workspace/boot/rg35xx-h
./roux boot build all
./roux boot unpack rg35xx-h      # the base kit's boot partition, to compare
```

## Allwinner (H700, A133)

- `device.dts`: the device tree, compiled to `dtb.bin`.
- `boot_package.cfg`: what `dragonsecboot` packs into `boot_package.fex` (U-Boot, monitor, SCP or dtbo, dtb).
- `bootimg.json`: the Android boot image header, including the kernel command line.
- `kernel.xz`, `ramdisk.gz`: the vendor kernel and ramdisk.
- `boot0.img.xz`, `env.img.xz`, `u-boot.bin.xz`, `monitor.bin.xz`, `scp.bin.xz`, `dtbo.bin.xz`: vendor pieces.
- Output: `boot0.img`, `boot_package.fex`, `env.img`, `boot.img`, `dtb.bin`, `SHA256SUMS`.

## Rockchip (RK3326, RK3576)

- `boot.json` names the kernel recipe (`recipes/kernel/`) and the device tree.
- Kernel configs and extra device trees are in `files/linux-rk3326` and `files/linux-rk3576`.
- `idbloader.img.xz`, `uboot.img.xz` or `u-boot.img.xz`, `resource.img.xz`: vendor bootloaders.
- `boot.ini` or `extlinux.conf`, logos, and vendor modules in `modules/`.
- Output: `boot/` (Image, device tree, boot files), `bootloader/`, `lib/modules/<version>/`.

## Devices new to MustardOS

`mgx-zero40`, `pwk-v20`, `pwk-v90s` and `xu20-v32` have boot sources but no base kit or `internal/device` folder yet.
