# Settings

| File               | What it is for                              |
| ------------------ | ------------------------------------------- |
| `local.conf`       | Your own settings, for this computer only   |
| `settings.conf`    | Every setting, what it does and its default |
| `repos.list`       | The MustardOS repositories Roux fetches     |
| `backgrounds.list` | Backgrounds shrunk to fit each screen       |
| `userdata.list`    | Card folders filled from a system folder    |
| `arch/`            | Compiler settings for each processor type   |

To change a setting, find its name in `settings.conf` and put your value in
`local.conf`. Make the file if it isn't there:

```sh
# build more at once, on a faster disk
ROUX_PARALLEL=6
ROUX_WORKSPACE=/mnt/fast/roux
```

- Write one `NAME=value` on each line. Values with spaces need no quotes.
- Delete a line to go back to the default.
- Updating Roux leaves `local.conf` alone. Deleting the Roux folder, or running
  `git clean -x`, deletes it.
- **Settings** in the menu and `./roux settings` change the same file.
- A setting given on the command line wins for that run, as in
  `ROUX_PARALLEL=2 ./roux image RG35XX-H`.
- Device settings are in `device/`, not here.
