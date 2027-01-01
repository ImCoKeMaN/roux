#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <ext2fs/ext2_fs.h>
#include <ext2fs/ext2fs.h>

#define LONGEST_EXTENT 32768U

static ext2_filsys fs;
static ext2fs_block_bitmap room;
static ext2_ino_t *folders;
static size_t folder_count, folder_room;
static ext2_ino_t *files;
static size_t file_count, file_room;
static char *line;
static size_t line_room;

static void fail(const char *what, const char *name, errcode_t code) {
    fprintf(stderr, "Error: %s %s: %s\n", what, name, code ? error_message(code) : "bad plan");
    exit(1);
}

static char *field(void) {
    ssize_t got = getdelim(&line, &line_room, 0, stdin);

    if (got <= 0) return NULL;
    char *copy = strdup(line);
    if (!copy) fail("reading", "plan", ENOMEM);
    return copy;
}

static unsigned long long number(const char *name) {
    char *text = field(), *end;

    if (!text) fail("reading", name, 0);
    unsigned long long value = strtoull(text, &end, 10);
    if (*end || end == text) fail("reading", name, 0);
    free(text);
    return value;
}

static void keep(ext2_ino_t **list, size_t *count, size_t *room, ext2_ino_t ino) {
    if (*count == *room) {
        *room = *room ? *room * 2 : 4096;
        *list = realloc(*list, *room * sizeof(**list));
        if (!*list) fail("reading", "plan", ENOMEM);
    }
    (*list)[(*count)++] = ino;
}

static ext2_ino_t parent_of(const char *name) {
    unsigned long long parent = number(name);

    if (parent >= folder_count) fail("placing", name, 0);
    return folders[parent];
}

static void stamp(struct ext2_inode_large *inode, long long mtime) {
    inode->i_atime = inode->i_ctime = inode->i_mtime = (__u32) mtime;
    inode->i_atime_extra = inode->i_ctime_extra = inode->i_mtime_extra = __encode_extra_time(mtime, 0);
}

static void restamp(ext2_ino_t ino, const char *name, unsigned mode, unsigned long long mtime) {
    struct ext2_inode_large inode;
    errcode_t code = ext2fs_read_inode_full(fs, ino, (struct ext2_inode *) &inode, sizeof(inode));

    if (code) fail("reading", name, code);
    inode.i_mode = (inode.i_mode & LINUX_S_IFMT) | (mode & 07777);
    stamp(&inode, mtime);
    code = ext2fs_write_inode_full(fs, ino, (struct ext2_inode *) &inode, sizeof(inode));
    if (code) fail("writing", name, code);
}

static ext2_ino_t new_inode(ext2_ino_t parent, const char *name, int type) {
    ext2_ino_t ino;
    errcode_t code = ext2fs_new_inode(fs, parent, LINUX_S_IFREG | 0755, 0, &ino);

    if (!code) code = ext2fs_link(fs, parent, name, ino, type | EXT2FS_LINK_EXPAND);
    if (code) fail("adding", name, code);
    ext2fs_inode_alloc_stats2(fs, ino, +1, 0);
    return ino;
}

static void folder(ext2_ino_t parent, const char *name, unsigned mode, unsigned long long mtime) {
    ext2_ino_t ino;
    errcode_t code = ext2fs_mkdir2(fs, parent, 0, 0, EXT2FS_LINK_EXPAND, name, &ino);

    if (code) fail("adding", name, code);
    restamp(ino, name, mode, mtime);
    keep(&folders, &folder_count, &folder_room, ino);
}

static void file(ext2_ino_t parent, const char *name, unsigned mode, unsigned long long mtime) {
    unsigned long long size = number(name), pieces = number(name);
    struct ext2_inode_large inode;
    struct ext2_inode *plain = (struct ext2_inode *) &inode;
    ext2_extent_handle_t handle;
    ext2_ino_t ino = new_inode(parent, name, EXT2_FT_REG_FILE);
    blk64_t total = 0;
    errcode_t code;

    keep(&files, &file_count, &file_room, ino);
    memset(&inode, 0, sizeof(inode));
    inode.i_mode = LINUX_S_IFREG | (mode & 07777);
    inode.i_links_count = 1;
    stamp(&inode, mtime);
    code = ext2fs_inode_size_set(fs, plain, size);
    if (!code) code = ext2fs_write_new_inode(fs, ino, plain);
    if (!code) code = ext2fs_read_inode_full(fs, ino, plain, sizeof(inode));
    if (!code) code = ext2fs_extent_open2(fs, ino, plain, &handle);
    if (!code) code = ext2fs_write_inode_full(fs, ino, plain, sizeof(inode));
    if (code) fail("adding", name, code);
    while (pieces--) {
        unsigned long long at = number(name), start = number(name), length = number(name);

        if (start + length > ext2fs_blocks_count(fs->super) || !ext2fs_test_block_bitmap_range2(room, start, length))
            fail("placing", name, EXT2_ET_BLOCK_ALLOC_FAIL);
        ext2fs_mark_block_bitmap_range2(room, start, length);
        ext2fs_block_alloc_stats_range(fs, start, length, +1);
        total += length;
        while (length) {
            struct ext2fs_extent extent;

            memset(&extent, 0, sizeof(extent));
            extent.e_pblk = start;
            extent.e_lblk = at;
            extent.e_len = length < LONGEST_EXTENT ? length : LONGEST_EXTENT;
            code = ext2fs_extent_insert(handle, EXT2_EXTENT_INSERT_AFTER, &extent);
            if (!code) code = ext2fs_extent_fix_parents(handle);
            if (code) fail("placing", name, code);
            start += extent.e_len;
            at += extent.e_len;
            length -= extent.e_len;
        }
    }
    ext2fs_extent_free(handle);
    code = ext2fs_read_inode_full(fs, ino, plain, sizeof(inode));
    if (!code) code = ext2fs_iblk_add_blocks(fs, plain, total);
    if (!code) code = ext2fs_write_inode_full(fs, ino, plain, sizeof(inode));
    if (code) fail("writing", name, code);
}

static void link_to(ext2_ino_t parent, const char *name, unsigned long long mtime) {
    char *target = field();
    ext2_ino_t ino;
    errcode_t code;

    if (!target) fail("reading", name, 0);
    code = ext2fs_new_inode(fs, parent, LINUX_S_IFLNK | 0755, 0, &ino);
    if (!code) code = ext2fs_symlink(fs, parent, ino, name, target);
    if (code == EXT2_ET_DIR_NO_SPACE) {
        code = ext2fs_expand_dir(fs, parent);
        if (!code) code = ext2fs_symlink(fs, parent, ino, name, target);
    }
    if (code) fail("adding", name, code);
    restamp(ino, name, 0777, mtime);
    free(target);
}

static void node(ext2_ino_t parent, const char *name, unsigned mode, unsigned long long mtime) {
    unsigned major = number(name), minor = number(name);
    struct ext2_inode_large inode;
    ext2_ino_t ino = new_inode(parent, name, EXT2_FT_CHRDEV);
    errcode_t code;

    memset(&inode, 0, sizeof(inode));
    inode.i_mode = LINUX_S_IFCHR | (mode & 07777);
    inode.i_links_count = 1;
    inode.i_block[0] = major * 256 + minor;
    stamp(&inode, mtime);
    code = ext2fs_write_new_inode(fs, ino, (struct ext2_inode *) &inode);
    if (code) fail("adding", name, code);
}

static void again(ext2_ino_t parent, const char *name) {
    unsigned long long first = number(name);
    struct ext2_inode_large inode;
    errcode_t code;

    if (first >= file_count) fail("linking", name, 0);
    code = ext2fs_read_inode_full(fs, files[first], (struct ext2_inode *) &inode, sizeof(inode));
    if (!code) code = ext2fs_link(fs, parent, name, files[first], EXT2_FT_REG_FILE | EXT2FS_LINK_EXPAND);
    inode.i_links_count++;
    if (!code) code = ext2fs_write_inode_full(fs, files[first], (struct ext2_inode *) &inode, sizeof(inode));
    if (code) fail("linking", name, code);
}

int main(int argc, char **argv) {
    blk64_t limit, block;
    errcode_t code;
    char *kind;

    if (argc != 3) {
        fprintf(stderr, "Usage: %s FILESYSTEM FIRST_FILE_BLOCK <PLAN\n", argv[0]);
        return 2;
    }
    limit = strtoull(argv[2], NULL, 10);
    initialize_ext2_error_table();
    code = ext2fs_open2(argv[1], NULL, EXT2_FLAG_RW | EXT2_FLAG_64BITS, 0, 0, unix_io_manager, &fs);
    if (!code) code = ext2fs_read_bitmaps(fs);
    if (!code) code = ext2fs_copy_bitmap(fs->block_map, &room);
    if (code) fail("opening", argv[1], code);
    if (limit <= fs->super->s_first_data_block || limit >= ext2fs_blocks_count(fs->super)) fail("opening", argv[1], EXT2_ET_INVALID_ARGUMENT);
    ext2fs_mark_block_bitmap_range2(fs->block_map, limit, ext2fs_blocks_count(fs->super) - limit);
    if (!ext2fs_has_feature_extents(fs->super)) fail("opening", argv[1], EXT2_ET_UNSUPP_FEATURE);
    keep(&folders, &folder_count, &folder_room, EXT2_ROOT_INO);
    while ((kind = field())) {
        char *name = field();

        if (!name) fail("reading", "plan", 0);
        if (*kind == 'R') {
            unsigned mode = number(name);

            restamp(EXT2_ROOT_INO, name, mode, number(name));
        } else {
            ext2_ino_t parent = parent_of(name);

            if (*kind == 'H') {
                again(parent, name);
            } else {
                unsigned mode = number(name);
                unsigned long long mtime = number(name);

                if (*kind == 'D') folder(parent, name, mode, mtime);
                else if (*kind == 'F') file(parent, name, mode, mtime);
                else if (*kind == 'L') link_to(parent, name, mtime);
                else if (*kind == 'N') node(parent, name, mode, mtime);
                else fail("reading", name, 0);
            }
        }
        free(name);
        free(kind);
    }
    for (block = fs->super->s_first_data_block; block < limit; block++)
        if (ext2fs_test_block_bitmap2(fs->block_map, block)) ext2fs_mark_block_bitmap2(room, block);
    ext2fs_free_block_bitmap(fs->block_map);
    fs->block_map = room;
    ext2fs_mark_bb_dirty(fs);
    code = ext2fs_close_free(&fs);
    if (code) fail("closing", argv[1], code);
    return 0;
}
