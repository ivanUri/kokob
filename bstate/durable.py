"""POSIX durability helpers; fail closed when directory sync is unavailable."""
import os
import tempfile
import json
import shutil
from pathlib import Path

def sync_dir(path):
    fd = os.open(path, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0))
    try:
        os.fsync(fd)
    finally:
        os.close(fd)

def mkdir_durable(path):
    if path.is_dir():
        return
    mkdir_durable(path.parent)
    path.mkdir()
    sync_dir(path.parent)

def publish_json(path, record):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        tmp = Path(f.name)
        try:
            f.write(json.dumps(record, sort_keys=True).encode())
            f.flush()
            os.fsync(f.fileno())
            f.close()
            os.replace(tmp, path)
            sync_dir(path.parent)
        finally:
            tmp.unlink(missing_ok=True)

def replace_verified(source, target, expected, desired, digest):
    mkdir_durable(target.parent)
    with tempfile.NamedTemporaryFile(dir=target.parent, delete=False) as f:
        tmp = Path(f.name)
        try:
            with source.open("rb") as src:
                shutil.copyfileobj(src, f)
            f.flush()
            os.fsync(f.fileno())
            f.close()
            if digest(tmp) != desired:
                raise ValueError("staged payload mismatch")
            if any(p.is_symlink() for p in (target, *target.parents)):
                raise ValueError("symlink target")
            actual = digest(target) if target.is_file() else None
            if actual != expected or (target.exists() and not target.is_file()):
                raise ValueError("target changed")
            os.replace(tmp, target)
            sync_dir(target.parent)
        finally:
            tmp.unlink(missing_ok=True)
