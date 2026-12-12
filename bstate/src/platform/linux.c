#define FUSE_USE_VERSION 31
#define _GNU_SOURCE
#include <fuse3/fuse.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <string.h>
#include <stdlib.h>
#include <dirent.h>
#include <sys/stat.h>

static int rootfd = -1;

/* Walk components relative to pinned directory descriptors, never follow links. */
static int resolve(const char *path, int flags) {
    if (!path || path[0] != '/') return -EINVAL;
    int fd = dup(rootfd);
    if (fd < 0) return -errno;
    if (!path[1]) return fd;
    char *copy = strdup(path + 1);
    if (!copy) { close(fd); return -ENOMEM; }
    char *cursor = copy, *part;
    while ((part = strsep(&cursor, "/")) != NULL) {
        if (!*part || !strcmp(part, ".") || !strcmp(part, "..")) {
            close(fd); free(copy); return -EINVAL;
        }
        int next = openat(fd, part, O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK |
                          (cursor ? O_RDONLY | O_DIRECTORY : flags));
        int saved = errno;
        close(fd);
        if (next < 0) { free(copy); return -saved; }
        fd = next;
    }
    free(copy);
    return fd;
}
static int bs_getattr(const char *path, struct stat *st, struct fuse_file_info *fi) {
    int fd = resolve(path, O_PATH);
    if (fd < 0) return fd;
    int rc = fstat(fd, st), saved = errno;
    close(fd);
    if (rc < 0) return -saved;
    if (!S_ISREG(st->st_mode) && !S_ISDIR(st->st_mode)) return -EOPNOTSUPP;
    return 0;
}
static int bs_open(const char *path, struct fuse_file_info *fi) {
    if ((fi->flags & O_ACCMODE) != O_RDONLY || (fi->flags & (O_TRUNC | O_CREAT | O_APPEND))) return -EROFS;
    int fd = resolve(path, O_RDONLY);
    if (fd < 0) return fd;
    struct stat st;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode)) { close(fd); return -EINVAL; }
    fi->fh = (uint64_t)fd;
    return 0;
}
static int bs_read(const char *path, char *buf, size_t size, off_t off, struct fuse_file_info *fi) {
    ssize_t n = pread((int)fi->fh, buf, size, off);
    return n < 0 ? -errno : (int)n;
}
static int bs_release(const char *path, struct fuse_file_info *fi) {
    return close((int)fi->fh) < 0 ? -errno : 0;
}
static int bs_readdir(const char *path, void *buf, fuse_fill_dir_t fill, off_t off,
                      struct fuse_file_info *fi, enum fuse_readdir_flags flags) {
    int fd = resolve(path, O_RDONLY | O_DIRECTORY);
    if (fd < 0) return fd;
    DIR *dir = fdopendir(fd);
    if (!dir) { int e = errno; close(fd); return -e; }
    struct dirent *entry;
    if (off) seekdir(dir, off);
    int result = 0;
    for (;;) {
        errno = 0;
        entry = readdir(dir);
        if (!entry) { result = -errno; break; }
        struct stat st;
        if (fstatat(fd, entry->d_name, &st, AT_SYMLINK_NOFOLLOW)) continue;
        if (!S_ISREG(st.st_mode) && !S_ISDIR(st.st_mode)) continue;
        if (fill(buf, entry->d_name, NULL, telldir(dir), 0)) break;
    }
    closedir(dir);
    return result;
}
int bstate_mount_ro(const char *backing, const char *mountpoint) {
    rootfd = open(backing, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (rootfd < 0) return -errno;
    struct fuse_operations ops = { .getattr = bs_getattr, .open = bs_open,
        .read = bs_read, .release = bs_release, .readdir = bs_readdir };
    char *argv[] = { "bstate", "-f", "-s", "-o", "ro,default_permissions", (char *)mountpoint, NULL };
    int rc = fuse_main(6, argv, &ops, NULL);
    close(rootfd); rootfd = -1;
    return rc;
}
