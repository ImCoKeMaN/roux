# Libretro cores

Every libretro core in a MustardOS image is built from a recipe in this folder. To add a core, make the pieces below,
then run `./roux check-cores <core>` and `./roux build libretro-<core>`. The check runs again before every rootfs build,
so a core that is out of place stops the build with a list of what to fix.

## Where everything goes

| What | Where |
|---|---|
| The core's recipe | `recipes/libretro/<core>/libretro-<core>.roux` |
| Sources it unpacks inside its own (submodules and bundles) | `recipes/libretro/<core>/<core>-<repository>.roux` |
| Its manifest | `files/libretro/<core>/manifest.json` |
| Its patches | `patches/libretro/<core>/*.patch` (and `<arch>/` or `<platform>/` below that) |
| Its place in the image | a `libretro-<core>` line in `sets/libretro.list` |

`<core>` is the core's short name, such as `2048` or `snes9x2010`. Each core owns all of its sources, even when another
core uses the same repository at the same commit; the archive is then only downloaded once. Nothing else goes in
`recipes/libretro`.

## The recipe

```
version = <full 40-character commit>
url = https://codeload.github.com/<owner>/<repository>/tar.gz/{version}
file = <repository>-<first 12 characters of the commit>.tar.gz
sha256 = <sha256 of that archive>
style = libretro
depends = toolchain
sysroot = no
makefile = Makefile.libretro
outputs = <core>_libretro.so

[options]
platform=unix
```

- Pin an exact commit, never a branch, and record the archive's sha256.
- `makefile` is the file make runs (`-f`). Use `makefile = none` when `[configure]` builds the core itself, as CMake
  cores do. `target` adds a make target, and `[options]` lines are make arguments, one per line.
- `outputs` lists what the build leaves behind, relative to where the build ends. The `.so` files are installed into
  `/opt/muos/share/core`.
- `[configure]` runs before make and `[install]` runs after it, in the same shell, so a `cd` carries on. Start
  `[configure]` with `set +u` and `cd "$SRC"`, and end `[install]` with `libretro_install`.
- `extra = <recipe>@<path>` unpacks a source recipe at a path inside the core, for submodules. Updating the core updates them to the new commit's pins.
- `hold = REASON` keeps the core at its pin through updates, such as while upstream's build needs porting.
- `strip = no` keeps debug symbols.

A source recipe has `version`, `url`, `file`, `sha256`, and `kind = source`.

## The manifest

The manifest says which systems the core runs, and it is the only place that information lives. When a rootfs is
built, Roux merges every installed core's manifest, and the manifests of standalone programs (`share/emulator/<name>/`),
into the system files the frontend reads.

```json
{
  "source": "https://github.com/<owner>/<repository>",
  "commit": "<the recipe's version>",
  "outputs": ["<core>_libretro.so"],
  "systems": {
    "<Namespace>": {
      "<System>": {
        "libretro": {
          "<entry key in lower case>": {
            "name": "Name shown in the frontend",
            "core": "<core>_libretro.so",
            "config": "RetroArch configuration folder name",
            "bios_required": 0
          }
        }
      }
    }
  }
}
```

Each system is defined once, in the manifest of its default core. That block also carries the system itself:

```json
    "<Namespace>": {
      "<System>": {
        "catalogue": "<System>",
        "lookup": 0,
        "default": "<entry key of the default core>",
        "friendly": ["folder names that map to this system"],
        "bios": [{"file": "<path under BIOS>", "hash": "<md5>"}],
        "runtime": "libretro",
        "libretro": { ... }
      }
    }
```

The namespace (`Nintendo`, `Sega`, `Arcade` and so on) groups systems the same way the frontend's
folders do. A core joining a system that another core already defines adds only its `libretro` entries. A new system goes in the
manifest of the core that should be its default. `./roux check-cores` makes sure every system is defined exactly once
and that its default is an entry some core or program adds.
