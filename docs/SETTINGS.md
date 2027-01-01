# Settings

How to change what Roux does on this computer.

## Changing a setting

Change these under **Settings** in the menu, or with a command:

```sh
# every setting, in sections, with its current value
./roux settings

# save one, or go back to its default
./roux settings set ROUX_PARALLEL 6
./roux settings reset ROUX_PARALLEL
```

- They are saved in `config/local.conf`, for this computer only. You can edit
  it by hand, with one `NAME=value` on each line.
- `config/settings.conf` lists every setting, what it does and its default.
- An environment variable wins for one run.
- `ROUX_JOBS` uses half of the processor cores unless you set a number.

The ones that affect build speed most:

| Setting                   | Default | What it sets                          |
| ------------------------- | ------- | ------------------------------------- |
| `ROUX_PARALLEL`           | 4       | Packages built at once                |
| `ROUX_JOBS`               | half    | Compile jobs shared by those packages |
| `ROUX_IMAGE_PARALLEL`     | 3       | Device images built at once           |
| `ROUX_PRIORITY`           | low     | `normal` gives builds an equal share  |
| `ROUX_MEMORY_RESERVE_MIB` | a tenth | Memory left free for other programs   |
| `ROUX_DISK_RESERVE_GIB`   | 20      | Disk space left free                  |
| `ROUX_KEEP_BUILDS`        | no      | `yes` keeps finished build folders    |
| `ROUX_PAUSE_MINUTES`      | 10      | Longest wait for memory or disk space |
| `ROUX_MEMORY_PER_JOB_MIB` | 1536    | Memory allowed for each compile job   |
| `ROUX_CCACHE`             | auto    | `0` turns ccache off, `1` requires it |
| `ROUX_CCACHE_SIZE`        | 30G     | Size of the compiler cache            |
| `ROUX_LOG_HISTORY_LINES`  | 5000    | Lines kept in the live log view       |
| `ROUX_LOG_HISTORY_MIB`    | 4       | Text kept in the live log view        |
| `ROUX_LOG_READ_KIB`       | 128     | Size of each log read                 |
| `ROUX_MANIFEST_KEEP`      | 20      | Manifests kept per image              |
| `ROUX_MANIFEST_DAYS`      | 30      | Days a manifest is kept               |
| `ROUX_DISK_REPORT_DAYS`   | 3       | Days between disk checks              |

- Other programs go first while Roux builds. It cannot use the memory you keep
  free. When memory or disk space runs short, or other programs are kept waiting
  for the disk, Roux pauses until that clears. It stops work only when a long
  wait has not helped.
- Packages building together share one pool of compile jobs, so a big one uses
  the jobs others leave free.
- Stopping Roux also stops every program it started.
- Fewer jobs start when memory runs short, so raise
  `ROUX_MEMORY_PER_JOB_MIB` if a big package still runs out.

## Advanced

How Roux saves time, under **Advanced** in the settings. The defaults suit most
computers, and none of these change which files an image holds.

| Setting                  | Default | What it sets                          |
| ------------------------ | ------- | ------------------------------------- |
| `ROUX_RELEASE_OVERLAP`   | yes     | Finish images while others build      |
| `ROUX_COMPRESS_PARALLEL` | auto    | Images compressed at once, `1` to `4` |
| `ROUX_COMPRESS_MEMORY`   | 60      | Memory for compressing, as a percent  |
| `ROUX_READ_FIRST`        | auto    | Read system files into memory first   |
| `ROUX_WRITE_ONCE`        | yes     | Write each image once, on btrfs       |
| `ROUX_SHARE_SYSTEM`      | yes     | Prepare each platform once            |
| `ROUX_SHARE_FILES`       | yes     | Write files in common once            |
| `ROUX_SHARE_BLOCKS`      | yes     | Compress parts in common once         |
| `ROUX_BLOCK_DAYS`        | 14      | Days to keep shared files and parts   |
| `ROUX_READ_CACHE`        | yes     | Read cached code into memory first    |
| `ROUX_SHARE_BUILDS`      | yes     | Copy builds between platforms         |
| `ROUX_SKIP_UNCHANGED`    | yes     | Skip the frontend when it is the same |

- `ROUX_RELEASE_OVERLAP=no` builds every image, then checks and compresses them.
- `ROUX_COMPRESS_PARALLEL=auto` uses 2, or 1 with less than 12 GB of memory or
  fewer than 4 jobs.
- `ROUX_COMPRESS_MEMORY` takes `20`, `40`, `60` or `80`, and the images being
  compressed share it. Less is slower.
- `ROUX_READ_FIRST=auto` does it for one image, `yes` always, `no` never. It
  helps most on a hard drive, and is skipped when memory is short or images
  share files.
- `ROUX_WRITE_ONCE=no` writes each image twice. btrfs then compresses the `.img`
  file and keeps checksums for it.
- `ROUX_SHARE_SYSTEM=no` copies the system for each image and prepares it there.
  Otherwise images for one platform start from the same prepared system. Roux
  copies it anyway where Linux does not allow this.
- `ROUX_SHARE_FILES=no` writes every file for each image. Otherwise images point
  to one copy of the files they have in common, which needs btrfs or XFS to save
  time.
- `ROUX_SHARE_BLOCKS=no` compresses each image from start to end. Otherwise a
  part that is the same as one in an earlier image is reused.
- `ROUX_BLOCK_DAYS` sets how long unused files and parts are kept for the next
  release. A full MustardOS release keeps about 19 GB in `workspace/shared`.
- `ROUX_READ_CACHE=no` leaves the compiler to look up cached code one file at a
  time, which is slow on a hard drive.
- `ROUX_SHARE_BUILDS=no` builds every package for every platform. Otherwise Roux
  copies one from another platform when everything it is built from matches.
- `ROUX_SKIP_UNCHANGED=no` builds the frontend every time.

## Storage folders

Put these on your fastest disk, under **Storage folders** in the settings:

| Setting           | Default                   | What it holds                |
| ----------------- | ------------------------- | ---------------------------- |
| `ROUX_WORKSPACE`  | `workspace`               | Images, releases, QEMU disks |
| `ROUX_TEMP`       | `workspace/tmp`           | Temporary files from builds  |
| `ROUX_OUT_ROOT`   | `workspace/output`        | Toolchains and packages      |
| `ROUX_SOURCES`    | `workspace/sources`       | Downloaded source archives   |
| `ROUX_CCACHE_DIR` | `workspace/output/ccache` | Compiler cache               |

- An `output/` or `sources/` folder from an older checkout is still used where
  it is.
- `ROUX_OUT_ROOT` and `ROUX_TEMP` make the most difference to build times.
- The startup check says when these are on a hard drive, USB drive, network
  share or anything else slow, and names a faster drive if one is mounted.
- Roux never uses `/tmp`, and refuses a folder that is held in memory.
- Changing a setting leaves the existing files where they are.
- Move `sources` and the compiler cache yourself to keep using them. Built
  packages remember their folder, so a new `ROUX_OUT_ROOT` builds again.
