#define _GNU_SOURCE
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <stdint.h>
#include <sys/stat.h>

static int same(const struct stat *a, const struct stat *b) {
    return a->st_dev == b->st_dev && a->st_ino == b->st_ino &&
        a->st_size == b->st_size && a->st_mode == b->st_mode &&
        a->st_nlink == b->st_nlink &&
        a->st_mtim.tv_sec == b->st_mtim.tv_sec && a->st_mtim.tv_nsec == b->st_mtim.tv_nsec &&
        a->st_ctim.tv_sec == b->st_ctim.tv_sec && a->st_ctim.tv_nsec == b->st_ctim.tv_nsec;
}

/* Source is a pinned readable descriptor. Stage is a private exclusive file.
 * Caller serializes mutations and removes stage on any error. */
int bstate_stage(int source, int stage, uint64_t limit) {
    struct stat before, after, dest;
    if (fstat(source, &before) || fstat(stage, &dest)) return -errno;
    if (!S_ISREG(before.st_mode) || before.st_nlink != 1 ||
        !S_ISREG(dest.st_mode) || dest.st_nlink != 1 || dest.st_size != 0 ||
        (before.st_dev == dest.st_dev && before.st_ino == dest.st_ino)) return -EINVAL;
    if (before.st_size < 0 || (uint64_t)before.st_size > limit) return -EFBIG;
    unsigned char buf[65536];
    off_t offset = 0;
    while (offset < before.st_size) {
        off_t remaining = before.st_size - offset;
        size_t count = remaining < (off_t)sizeof(buf) ? (size_t)remaining : sizeof(buf);
        ssize_t n = pread(source, buf, count, offset);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) return -errno;
        if (!n) return -ESTALE;
        ssize_t done = 0;
        while (done < n) {
            ssize_t w = pwrite(stage, buf + done, (size_t)(n - done), offset + done);
            if (w < 0 && errno == EINTR) continue;
            if (w < 0) return -errno;
            if (!w) return -EIO;
            done += w;
        }
        offset += n;
    }
    if (fstat(source, &after)) return -errno;
    if (!same(&before, &after)) return -ESTALE;
    if (fsync(stage)) return -errno;
    return 0;
}
