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

#include <stdio.h>
#include <sys/random.h>
#include <sys/file.h>
extern int bstate_validate_completed(void *, const char *, const unsigned char *, size_t);
static int completed_record(void *ctx, int dir, const char *name) {
    int fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return -1;
    struct stat st;
    unsigned char buf[65537];
    size_t used = 0;
    int rc = -1;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_nlink != 1 || st.st_size < 1 || st.st_size > 65536) goto done;
    while (used < sizeof(buf)) {
        ssize_t n = read(fd, buf + used, sizeof(buf) - used);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) goto done;
        if (!n) break;
        used += (size_t)n;
    }
    if (used == (size_t)st.st_size) rc = bstate_validate_completed(ctx, name, buf, used);
done:
    close(fd);
    return rc;
}
#include <stdint.h>
static void *runtime_ctx;
static const char *journal_path;
extern int bstate_mutate(void *, const char *, const char *, const char *, int, int, const unsigned char *, size_t, int64_t, int);

int bstate_open_journal(const char *path) {
    int fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return -errno;
    struct stat st;
    if (fstat(fd, &st) || st.st_uid != geteuid() || (st.st_mode & 077)) { close(fd); return -EPERM; }
    if (flock(fd, LOCK_EX | LOCK_NB)) { close(fd); return -EBUSY; }
    return fd;
}
int bstate_verify_journal(void *ctx, int fd) {
    /* Reopen directory to avoid sharing the original descriptor offset. */
    int scan = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (scan < 0) return -errno;
    DIR *d = fdopendir(scan);
    if (!d) { close(scan); return -EIO; }
    struct dirent *e;
    int dirty = 0;
    for (;;) {
        errno = 0;
        e = readdir(d);
        if (!e) { if (errno) dirty = 1; break; }
        if (strcmp(e->d_name, ".") && strcmp(e->d_name, "..") && completed_record(ctx, fd, e->d_name)) { dirty = 1; break; }
    }
    closedir(d);
    return dirty ? -EBUSY : 0;
}
static int mutate(const char *path, int fd, const char *data, size_t len, off_t offset, int trunc) {
    unsigned char random[16];
    if (getrandom(random, sizeof(random), 0) != sizeof(random)) return -EIO;
    char id[33];
    for (int i = 0; i < 16; ++i) snprintf(id + 2*i, 3, "%02x", random[i]);
    char *stage = NULL;
    if (asprintf(&stage, "%s/%s.stage", journal_path, id) < 0) return -ENOMEM;
    int s = open(stage, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (s < 0) { int e = errno; free(stage); return -e; }
    int rc = bstate_mutate(runtime_ctx, id, path+1, stage, s, fd, (const unsigned char *)data, len, offset, trunc);
    close(s); unlink(stage); free(stage);
    return rc;
}
static int rw_open(const char *path, struct fuse_file_info *fi) {
    if (fi->flags & O_CREAT) return -EOPNOTSUPP;
    if ((fi->flags & O_TRUNC) && (fi->flags & O_ACCMODE) == O_RDONLY) return -EINVAL;
    int fd = resolve(path, (fi->flags & O_ACCMODE) == O_RDONLY ? O_RDONLY : O_RDWR);
    if (fd < 0) return fd;
    struct stat st;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_nlink != 1) { close(fd); return -EOPNOTSUPP; }
    fi->fh = (uint64_t)fd;
    if (fi->flags & O_TRUNC) {
        int rc = mutate(path, fd, NULL, 0, 0, 1);
        if (rc < 0) { close(fd); return rc; }
    }
    fi->direct_io = 1;
    return 0;
}
static int rw_write(const char *path, const char *buf, size_t len, off_t off, struct fuse_file_info *fi) {
    if ((fi->flags & O_ACCMODE) == O_RDONLY) return -EBADF;
    if (!len) return 0;
    if (fi->flags & O_APPEND) {
        struct stat st;
        if (fstat((int)fi->fh, &st)) return -errno;
        off = st.st_size;
    }
    return mutate(path, (int)fi->fh, buf, len, off, 0);
}
static int rw_truncate(const char *path, off_t size, struct fuse_file_info *fi) {
    if (fi && (fi->flags & O_ACCMODE) == O_RDONLY) return -EBADF;
    int fd = fi ? (int)fi->fh : resolve(path, O_RDWR);
    if (fd < 0) return fd;
    int rc = mutate(path, fd, NULL, 0, size, 1);
    if (!fi) close(fd);
    return rc;
}
int bstate_mount_experimental(const char *backing, const char *mountpoint, const char *journal, void *ctx) {
    /* Explicit experimental mode: operator must provide disjoint canonical paths. */
    rootfd = open(backing, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (rootfd < 0) return -errno;
    runtime_ctx = ctx; journal_path = journal;
    struct fuse_operations ops = { .getattr = bs_getattr, .open = rw_open,
        .read = bs_read, .release = bs_release, .readdir = bs_readdir,
        .write = rw_write, .truncate = rw_truncate };
    char *argv[] = { "bstate", "-f", "-s", "-o", "default_permissions", (char *)mountpoint, NULL };
    int rc = fuse_main(6, argv, &ops, NULL);
    close(rootfd); rootfd = -1; runtime_ctx = NULL; journal_path = NULL;
    return rc;
}

/* Validate existing directories before opening the store or mounting. */
static int contains_path(const char *a, const char *b) {
    size_t n = strlen(a);
    return !strcmp(a,b) || (!strncmp(a,b,n) && (n == 1 || b[n] == '/'));
}
int bstate_validate_layout(const char *backing, const char *mountpoint, const char *store, const char *journal) {
    const char *input[] = { backing, mountpoint, store, journal };
    char *paths[4] = {0};
    int result = -EINVAL;
    for (int i=0;i<4;i++) {
        if (!input[i]) continue;
        paths[i] = realpath(input[i], NULL);
        if (!paths[i] || strcmp(paths[i], input[i])) goto done;
        struct stat st;
        if (stat(paths[i], &st) || !S_ISDIR(st.st_mode)) goto done;
        for (int j=0;j<i;j++) {
            if (paths[j] && (contains_path(paths[j],paths[i]) || contains_path(paths[i],paths[j]))) goto done;
        }
    }
    DIR *d = opendir(mountpoint);
    if (!d) goto done;
    result = 0;
    struct dirent *e;
    for (;;) {
        errno = 0;
        e = readdir(d);
        if (!e) { if (errno) result = -errno; break; }
        if (strcmp(e->d_name,".") && strcmp(e->d_name,"..")) { result = -ENOTEMPTY; break; }
    }
    closedir(d);
done:
    for (int i=0;i<4;i++) free(paths[i]);
    return result;
}
