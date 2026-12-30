#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <linux/fb.h>
#include <sys/ioctl.h>
#include <sys/klog.h>
#include <sys/mman.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <sys/wait.h>
#include <unistd.h>

#define ROOT_DIR "/root"
#define LOG_DIR  "/log"
#define OPTIONS  "/etc/rootcheck.conf"
#define E2FSCK   "/sbin/e2fsck"
#define SCREEN   "/dev/tty0"
#define DISPLAY  "/dev/fb0"
#define LOGO     "/logo.ppm"

#define FSCK_FIXED   (1 | 2)
#define FSCK_UNFIXED 4

#define WAIT_STEP_US 20000
#define WAIT_NOTE    500
#define WAIT_LIMIT   3000
#define HOLD_SECONDS 60
#define SHOWN_LINES  12
#define LOGO_WIDTH   4096
#define LOG_SIZE     (512 * 1024)
#define KLOG_ALL     3

static char cmdline[4096];
static char log_device[256];
static int own_nodes;

static void note(const char *path, const char *fmt, ...) {
    char line[512];
    va_list args;
    va_start(args, fmt);
    const int len = vsnprintf(line, sizeof(line), fmt, args);
    va_end(args);

    const int fd = open(path, O_WRONLY | O_CLOEXEC | O_NOCTTY);
    if (fd < 0 || len <= 0) return;

    const size_t size = (size_t) len < sizeof(line) ? (size_t) len : sizeof(line) - 1;
    const ssize_t done = write(fd, line, size);
    (void) done;
    close(fd);
}

#define LOG(...)  note("/dev/kmsg", "<5>rootcheck: " __VA_ARGS__)

static void attach_screen(void) {
    static int attached;
    const struct fb_con2fbmap map = {.console = 1, .framebuffer = 0};
    struct fb_var_screeninfo view;
    if (attached) return;

    const int fd = open(DISPLAY, O_RDWR | O_CLOEXEC);
    if (fd < 0) return;

    attached = 1;
    if (ioctl(fd, FBIOPUT_CON2FBMAP, &map) < 0) LOG("%s has no text console: %s\n", DISPLAY, strerror(errno));
    if (ioctl(fd, FBIOGET_VSCREENINFO, &view) == 0) ioctl(fd, FBIOPAN_DISPLAY, &view);
    close(fd);
}

#define SHOW(...) (attach_screen(), note(SCREEN, __VA_ARGS__))

static uint32_t pixel(const struct fb_var_screeninfo *view, const uint8_t *rgb) {
    const uint32_t clear = view->transp.length ? (0xffU >> (8 - view->transp.length)) << view->transp.offset : 0;
    return clear | (uint32_t) rgb[0] << view->red.offset | (uint32_t) rgb[1] << view->green.offset
           | (uint32_t) rgb[2] << view->blue.offset;
}

static void show_logo(void) {
    static uint8_t row[LOGO_WIDTH * 3];
    struct fb_var_screeninfo view;
    struct fb_fix_screeninfo fixed;
    unsigned width = 0;
    unsigned height = 0;

    FILE *logo = fopen(LOGO, "re");
    if (!logo) return;

    const int fd = open(DISPLAY, O_RDWR | O_CLOEXEC);
    if (fd < 0 || ioctl(fd, FBIOGET_VSCREENINFO, &view) != 0 || ioctl(fd, FBIOGET_FSCREENINFO, &fixed) != 0) {
        LOG("no logo, %s could not be read: %s\n", DISPLAY, strerror(errno));
    } else if (
        fscanf(logo, "P6 %u %u 255%*c", &width, &height) != 2 || width != view.xres || height != view.yres
        || width > LOGO_WIDTH || view.bits_per_pixel != 32
        || (size_t) (view.yoffset + height) * fixed.line_length > fixed.smem_len
    ) {
        LOG("no logo, it is %ux%u and the screen is %ux%u at %u bits\n", width, height, view.xres, view.yres,
            view.bits_per_pixel);
    } else {
        uint8_t *screen = mmap(NULL, fixed.smem_len, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
        if (screen == MAP_FAILED) {
            LOG("no logo, %s could not be mapped: %s\n", DISPLAY, strerror(errno));
        } else {
            for (unsigned y = 0; y < height && fread(row, 3, width, logo) == width; y++) {
                uint32_t *line = (uint32_t *) (screen + (size_t) (view.yoffset + y) * fixed.line_length) + view.xoffset;
                for (unsigned x = 0; x < width; x++) line[x] = pixel(&view, row + (size_t) x * 3);
            }
            munmap(screen, fixed.smem_len);
            ioctl(fd, FBIOPAN_DISPLAY, &view);
            LOG("the logo is on the screen\n");
        }
    }

    if (fd >= 0) close(fd);
    fclose(logo);
}

static int relevant(const char *line) {
    static const char *const words[] = {"mmc", "EXT4", "JBD2", "I/O error", "rootcheck", "blk_update", "Buffer I/O"};
    for (size_t index = 0; index < sizeof(words) / sizeof(words[0]); index++)
        if (strstr(line, words[index])) return 1;
    return 0;
}

static void show_kernel_lines(void) {
    static char kept[SHOWN_LINES][200];
    unsigned count = 0;
    const int fd = open("/dev/kmsg", O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return;

    char record[1024];
    for (;;) {
        const ssize_t got = read(fd, record, sizeof(record) - 1);
        if (got < 0 && errno == EPIPE) continue;
        if (got <= 0) break;
        record[got] = '\0';
        const char *text = strchr(record, ';');
        if (!text || !relevant(++text)) continue;
        snprintf(kept[count % SHOWN_LINES], sizeof(kept[0]), "%.*s", (int) strcspn(text, "\n"), text);
        count++;
    }
    close(fd);

    const unsigned first = count > SHOWN_LINES ? count - SHOWN_LINES : 0;
    for (unsigned index = first; index < count; index++) SHOW("  %s\n", kept[index % SHOWN_LINES]);
}

static void make_node(const char *folder, const char *entry, const mode_t kind) {
    char path[300];
    char line[300];
    char name[256] = "";
    unsigned major_number = 0;
    unsigned minor_number = 0;
    unsigned mode = 0600;

    snprintf(path, sizeof(path), "%s/%s/uevent", folder, entry);
    FILE *uevent = fopen(path, "re");
    if (!uevent) return;
    while (fgets(line, sizeof(line), uevent)) {
        line[strcspn(line, "\n")] = '\0';
        sscanf(line, "MAJOR=%u", &major_number);
        sscanf(line, "MINOR=%u", &minor_number);
        sscanf(line, "DEVMODE=%o", &mode);
        sscanf(line, "DEVNAME=%255s", name);
    }
    fclose(uevent);
    if (!name[0]) return;

    snprintf(path, sizeof(path), "/dev/%s", name);
    if (access(path, F_OK) == 0) return;
    for (char *slash = strchr(path + 5, '/'); slash; slash = strchr(slash + 1, '/')) {
        *slash = '\0';
        mkdir(path, 0755);
        *slash = '/';
    }
    mknod(path, kind | (mode & 0777), makedev(major_number, minor_number));
}

static void make_nodes(void) {
    static const struct {
        const char *folder;
        mode_t kind;
    } sources[] = {{"/sys/dev/block", S_IFBLK}, {"/sys/dev/char", S_IFCHR}};

    if (!own_nodes) return;
    for (size_t index = 0; index < sizeof(sources) / sizeof(sources[0]); index++) {
        DIR *entries = opendir(sources[index].folder);
        for (struct dirent *entry; entries && (entry = readdir(entries));)
            if (entry->d_name[0] != '.') make_node(sources[index].folder, entry->d_name, sources[index].kind);
        if (entries) closedir(entries);
    }
}

static void save_log(void) {
    static char lines[LOG_SIZE];
    if (!log_device[0]) return;

    make_nodes();
    mkdir(LOG_DIR, 0755);
    if (mount(log_device, LOG_DIR, "vfat", 0, NULL) != 0) {
        LOG("could not mount %s for the log: %s\n", log_device, strerror(errno));
        return;
    }

    const int size = klogctl(KLOG_ALL, lines, sizeof(lines));
    const int fd = open(LOG_DIR "/rootcheck.log", O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd >= 0 && size > 0) {
        const ssize_t done = write(fd, lines, (size_t) size);
        (void) done;
        fsync(fd);
    }
    if (fd >= 0) close(fd);
    umount(LOG_DIR);
}

static void give_up(const char *fmt, const char *device) {
    char reason[300];
    snprintf(reason, sizeof(reason), fmt, device);
    LOG("%s\n", reason);
    SHOW("\n  %s\n\n", reason);
    show_kernel_lines();
    save_log();
    SHOW("\n  Restarting in %d seconds\n", HOLD_SECONDS);
    sync();
    sleep(HOLD_SECONDS);
    reboot(RB_AUTOBOOT);
    _exit(1);
}

static int option(const char *name, char *value, const size_t size) {
    const size_t len = strlen(name);
    int found = 0;

    for (const char *word = cmdline; *word;) {
        const size_t span = strcspn(word, " \n");
        if (span >= len && strncmp(word, name, len) == 0 && (span == len || name[len - 1] == '=')) {
            snprintf(value, size, "%.*s", (int) (span - len), word + len);
            found = 1;
        }
        word += span;
        word += strspn(word, " \n");
    }

    return found;
}

static int is_ext(const char *device) {
    uint8_t magic[2] = {0};
    const int fd = open(device, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 0;

    const ssize_t got = pread(fd, magic, sizeof(magic), 1024 + 56);
    close(fd);

    return got == sizeof(magic) && magic[0] == 0x53 && magic[1] == 0xEF;
}

static int ext_uuid(const char *device, char *text, const size_t size) {
    uint8_t raw[16];
    const int fd = open(device, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    const ssize_t got = pread(fd, raw, sizeof(raw), 1024 + 104);
    close(fd);
    if (got != sizeof(raw) || !is_ext(device)) return -1;
    snprintf(
        text, size, "%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x", raw[0], raw[1], raw[2],
        raw[3], raw[4], raw[5], raw[6], raw[7], raw[8], raw[9], raw[10], raw[11], raw[12], raw[13], raw[14], raw[15]
    );
    return 0;
}

static int resolve_root(const char *spec, char *device, const size_t size) {
    if (strncmp(spec, "/dev/", 5) == 0) {
        snprintf(device, size, "%s", spec);
        return 0;
    }

    const int by_label = strncmp(spec, "PARTLABEL=", 10) == 0;
    const char *wanted = spec + (by_label ? 10 : 5);
    DIR *blocks = opendir("/sys/class/block");
    if (!blocks) return -1;

    int found = 0;
    for (struct dirent *entry; !found && (entry = readdir(blocks));) {
        if (entry->d_name[0] == '.') continue;
        char path[300];
        char candidate[300];
        snprintf(candidate, sizeof(candidate), "/dev/%s", entry->d_name);
        if (by_label) {
            snprintf(path, sizeof(path), "/sys/class/block/%s/uevent", entry->d_name);
            FILE *uevent = fopen(path, "re");
            char line[300];
            while (uevent && !found && fgets(line, sizeof(line), uevent)) {
                line[strcspn(line, "\n")] = '\0';
                found = strncmp(line, "PARTNAME=", 9) == 0 && strcmp(line + 9, wanted) == 0;
            }
            if (uevent) fclose(uevent);
        } else {
            char uuid[40];
            found = ext_uuid(candidate, uuid, sizeof(uuid)) == 0 && strcasecmp(uuid, wanted) == 0;
        }
        if (found) {
            const size_t len = strlen(candidate);
            found = len < size;
            if (found) memcpy(device, candidate, len + 1);
        }
    }
    closedir(blocks);
    return found ? 0 : -1;
}

static int root_ready(const char *spec, char *device, const size_t size) {
    struct stat info;
    make_nodes();
    return resolve_root(spec, device, size) == 0 && stat(device, &info) == 0 && S_ISBLK(info.st_mode);
}

static void show_block_devices(void) {
    char names[512] = "";
    size_t used = 0;
    DIR *blocks = opendir("/sys/class/block");
    for (struct dirent *entry; blocks && (entry = readdir(blocks));) {
        if (entry->d_name[0] == '.' || strncmp(entry->d_name, "ram", 3) == 0 || strncmp(entry->d_name, "loop", 4) == 0)
            continue;
        const int wrote = snprintf(names + used, sizeof(names) - used, " %s", entry->d_name);
        if (wrote < 0 || (size_t) wrote >= sizeof(names) - used) break;
        used += (size_t) wrote;
    }
    if (blocks) closedir(blocks);
    LOG("block devices:%s\n", used ? names : " none");
    SHOW("\n  Storage found:%s\n", used ? names : " none");
}

static int check(const char *device, const char *mode) {
    int out[2];
    if (pipe2(out, O_CLOEXEC) != 0) return FSCK_UNFIXED;

    const pid_t pid = fork();
    if (pid == 0) {
        dup2(out[1], STDOUT_FILENO);
        dup2(out[1], STDERR_FILENO);
        execl(E2FSCK, E2FSCK, mode, device, (char *) NULL);
        _exit(127);
    }

    close(out[1]);
    if (pid < 0) {
        close(out[0]);
        return FSCK_UNFIXED;
    }

    FILE *stream = fdopen(out[0], "r");
    char line[400];
    int lines = 0;

    while (stream && fgets(line, sizeof(line), stream)) {
        line[strcspn(line, "\r\n")] = '\0';
        if (line[0] && lines++ < 40) LOG("%s\n", line);
    }
    if (stream) fclose(stream);

    int status = 0;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {
    }

    const int code = WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
    LOG("e2fsck %s %s returned %d\n", mode, device, code);
    return code;
}

static int repair(const char *device) {
    SHOW("\n  Repairing storage, please don't turn off the power...\n");
    const int code = check(device, "-fy");
    SHOW(code & ~FSCK_FIXED ? "  Some of the damage could not be repaired\n" : "  Done\n");
    sync();
    return code;
}

int main(int argc, char **argv) {
    (void) argc;

    char device[256] = "";
    char type[32] = "ext4";
    char flags[256] = "";
    char init[256] = "/sbin/init";
    char unused[8];

    mkdir("/dev", 0755);
    mkdir("/proc", 0755);
    mkdir("/sys", 0755);
    mkdir(ROOT_DIR, 0755);
    mount("proc", "/proc", "proc", 0, NULL);
    mount("sysfs", "/sys", "sysfs", 0, NULL);
    if (mount("devtmpfs", "/dev", "devtmpfs", MS_NOSUID, "mode=0755") != 0) {
        own_nodes = mount("tmpfs", "/dev", "tmpfs", MS_NOSUID, "mode=0755") == 0;
        mknod("/dev/console", S_IFCHR | 0600, makedev(5, 1));
        make_nodes();
    }
    show_logo();

    int fd = open(OPTIONS, O_RDONLY | O_CLOEXEC);
    if (fd < 0) fd = open("/proc/cmdline", O_RDONLY | O_CLOEXEC);
    if (fd >= 0) {
        const ssize_t got = read(fd, cmdline, sizeof(cmdline) - 1);
        if (got > 0) cmdline[got] = '\0';
        close(fd);
    }

    char spec[256] = "";
    option("root=", spec, sizeof(spec));
    option("rootfstype=", type, sizeof(type));
    option("rootflags=", flags, sizeof(flags));
    option("init=", init, sizeof(init));
    option("log=", log_device, sizeof(log_device));
    const unsigned long access_mode = option("rw", unused, sizeof(unused)) ? 0 : MS_RDONLY;

    if (strncmp(spec, "/dev/", 5) != 0 && strncmp(spec, "PARTLABEL=", 10) != 0 && strncmp(spec, "UUID=", 5) != 0)
        give_up("root=%s is not a device path, PARTLABEL= or UUID=", spec);

    for (int step = 1; !root_ready(spec, device, sizeof(device)); step++) {
        if (step == WAIT_LIMIT) {
            show_block_devices();
            give_up("%s did not appear", spec);
        }
        if (step % WAIT_NOTE == 0) {
            SHOW("\n  Waiting for %s\n", spec);
            LOG("still waiting for %s\n", spec);
        }
        usleep(WAIT_STEP_US);
    }

    if (strcmp(spec, device) != 0) LOG("root=%s is %s\n", spec, device);
    const int trace = option("trace", unused, sizeof(unused));
    if (trace) save_log();
    int repaired = 0;
    if (is_ext(device)) {
        if (check(device, "-p") & ~FSCK_FIXED) {
            repair(device);
            repaired = 1;
        }
    } else {
        LOG("%s is not ext2, ext3 or ext4, so it was not checked\n", device);
    }

    while (mount(device, ROOT_DIR, type, access_mode, flags[0] ? flags : NULL) != 0) {
        LOG("could not mount %s as %s: %s\n", device, type, strerror(errno));
        if (repaired || !is_ext(device)) give_up("Could not open %s, even after a repair", device);
        repair(device);
        repaired = 1;
    }

    if (trace) {
        LOG("%s is open, starting %s\n", device, init);
        save_log();
    }

    unlink(E2FSCK);
    unlink("/etc/e2fsck.conf");
    unlink(OPTIONS);
    unlink(LOGO);
    unlink("/init");
    unlink("/rdinit");

    umount2("/proc", MNT_DETACH);
    umount2("/sys", MNT_DETACH);
    if (mount("/dev", ROOT_DIR "/dev", NULL, MS_MOVE, NULL) != 0) umount2("/dev", MNT_DETACH);

    if (chdir(ROOT_DIR) != 0 || mount(".", "/", NULL, MS_MOVE, NULL) != 0 || chroot(".") != 0 || chdir("/") != 0)
        give_up("Could not switch to the system on %s", device);

    const int console = open("/dev/console", O_RDWR | O_NOCTTY);
    if (console >= 0) {
        dup2(console, STDIN_FILENO);
        dup2(console, STDOUT_FILENO);
        dup2(console, STDERR_FILENO);
        if (console > STDERR_FILENO) close(console);
    }

    argv[0] = init;
    execv(init, argv);
    note("/dev/kmsg", "<3>rootcheck: could not start %s: %s\n", init, strerror(errno));
    give_up("Could not start the system on %s", device);
    return 1;
}
