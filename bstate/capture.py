"""Filesystem capture primitives. Trusted, quiescent workspace only."""
import hashlib
import os
import stat

def fingerprint(s):
    return (s.st_dev, s.st_ino, s.st_mode, s.st_size, s.st_mtime_ns, s.st_ctime_ns)

def capture_file(source, destination, budget):
    """Bound actual bytes, reject replacement and detectable concurrent writes."""
    before = source.lstat()
    if not stat.S_ISREG(before.st_mode) or before.st_size > budget:
        raise ValueError("unsupported file or capture budget exceeded")
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_BINARY", 0) | getattr(os, "O_NONBLOCK", 0)
    h = hashlib.sha256()
    count = 0
    with os.fdopen(os.open(source, flags), "rb") as src:
        if fingerprint(os.fstat(src.fileno())) != fingerprint(before):
            raise ValueError("source replaced")
        with destination.open("xb") as dst:
            while True:
                block = src.read(min(65536, budget - count + 1))
                if not block:
                    break
                count += len(block)
                if count > budget:
                    raise ValueError("capture budget exceeded")
                h.update(block)
                dst.write(block)
        if fingerprint(os.fstat(src.fileno())) != fingerprint(before):
            raise ValueError("source changed")
    if count != before.st_size or fingerprint(source.lstat()) != fingerprint(before):
        raise ValueError("source changed")
    return h.hexdigest(), count, fingerprint(before)

def verify_inventory(root, scan, ignore, observed):
    """Detect inventory/metadata changes; not an atomic snapshot proof."""
    remaining = dict(observed)
    for key, path in scan(root, ignore):
        if key not in remaining or fingerprint(path.lstat()) != remaining.pop(key):
            raise ValueError("workspace changed during capture: " + key)
    if remaining:
        raise ValueError("workspace entries disappeared during capture")
