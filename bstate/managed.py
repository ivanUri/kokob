"""Opt-in managed writes; does not intercept external processes."""
import os
import tempfile
from pathlib import Path

def replace_file(store, root, key, payload, expected, safe_path, digest, checkpoint, locked):
    """Capture a durable workspace checkpoint before a cooperative write."""
    import uuid
    root = root.resolve()
    target = root / safe_path(key)
    with locked(store, root):
        if any(p.is_symlink() for p in (target, *target.parents)):
            raise ValueError("symlink path")
        if not target.is_file() or digest(target) != expected:
            raise ValueError("expected content mismatch")
        name = "before-write-" + uuid.uuid4().hex
        checkpoint(store, root, name, None)
        if digest(target) != expected:
            raise ValueError("source changed after checkpoint")
        with tempfile.NamedTemporaryFile(dir=target.parent, delete=False) as f:
            stage = Path(f.name)
            try:
                f.write(payload)
                f.flush()
                os.fsync(f.fileno())
                f.close()
                if any(p.is_symlink() for p in (target, *target.parents)) or digest(target) != expected:
                    raise ValueError("source changed before replacement")
                os.chmod(stage, target.stat().st_mode & 0o777)
                os.replace(stage, target)
            finally:
                stage.unlink(missing_ok=True)
        return {"checkpoint": name, "path": key}
