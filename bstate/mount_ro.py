"""Read-only Linux FUSE prototype using fusepy/libfuse2.
Trusted backing tree, no external mutation during mount. No symlink traversal.
"""
import argparse
import errno
import os
import stat
from pathlib import Path

def main():
    from fuse import FUSE, Operations, FuseOSError
    parser = argparse.ArgumentParser()
    parser.add_argument("backing", type=Path)
    parser.add_argument("mountpoint", type=Path)
    args = parser.parse_args()
    root = args.backing.resolve(strict=True)
    mount = args.mountpoint.resolve(strict=True)
    if not root.is_dir() or not mount.is_dir() or root == mount or root in mount.parents or mount in root.parents:
        parser.error("backing and mountpoint must be disjoint directories")
    if any(mount.iterdir()):
        parser.error("mountpoint must be empty")

    class ReadOnly(Operations):
        def path(self, name):
            parts = name.split("/")[1:]
            if name == "/":
                return root
            if not name.startswith("/") or any(p in ("", ".", "..") for p in parts):
                raise FuseOSError(errno.EINVAL)
            path = root
            for part in parts:
                path = path / part
                if path.is_symlink():
                    raise FuseOSError(errno.ELOOP)
            return path

        def getattr(self, path, fh=None):
            s = os.lstat(self.path(path))
            if not (stat.S_ISREG(s.st_mode) or stat.S_ISDIR(s.st_mode)):
                raise FuseOSError(errno.EOPNOTSUPP)
            return {k: getattr(s, k) for k in ("st_mode", "st_ino", "st_dev", "st_nlink", "st_uid", "st_gid", "st_size", "st_atime", "st_mtime", "st_ctime")}

        def readdir(self, path, fh):
            return [".", ".."] + [p.name for p in self.path(path).iterdir() if not p.is_symlink() and (p.is_file() or p.is_dir())]

        def open(self, path, flags):
            if flags & (os.O_ACCMODE | os.O_TRUNC | os.O_CREAT | os.O_APPEND):
                raise FuseOSError(errno.EROFS)
            target = self.path(path)
            if not target.is_file():
                raise FuseOSError(errno.EINVAL)
            return os.open(target, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)

        def read(self, path, size, offset, fh):
            return os.pread(fh, size, offset)

        def release(self, path, fh):
            os.close(fh)
            return 0

        def access(self, path, mode):
            if mode & os.W_OK:
                raise FuseOSError(errno.EROFS)
            if not os.access(self.path(path), mode):
                raise FuseOSError(errno.EACCES)
            return 0

    FUSE(ReadOnly(), str(mount), foreground=True, ro=True, nothreads=True, default_permissions=True)

if __name__ == "__main__":
    main()
