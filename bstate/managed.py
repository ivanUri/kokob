"""Cooperative single-file before-image capture, not OS interception."""
import hashlib
import json
import tempfile
import uuid
from pathlib import Path
from capture import capture_file
from durable import replace_verified, publish_json, mkdir_durable

def replace_file(store, root, key, payload, expected, safe_path, digest, locked):
    root = root.resolve()
    if root == store.root or root in store.root.parents or store.root in root.parents:
        raise ValueError("workspace and store must be disjoint")
    target = root / safe_path(key)
    with locked(store, root):
        if any(p.is_symlink() for p in (target, *target.parents)):
            raise ValueError("symlink path")
        store.ensure()
        operation = uuid.uuid4().hex
        directory = store.root.with_name(store.root.name + ".writes")
        mkdir_durable(directory)
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            old = base / "old"
            sha, _, _ = capture_file(target, old, 1024**3)
            if sha != expected:
                raise ValueError("expected content mismatch")
            revision = store.call("put", "bstate", "file-" + hashlib.sha256(key.encode()).hexdigest(), str(old))["revision"]
            new = base / "new"
            new_sha, _, _ = capture_file(payload, new, 1024**3)
            record = {"id": operation, "workspace": str(root), "path": key,
                      "revision": revision, "before": sha, "after": new_sha, "status": "prepared"}
            journal = directory / (operation + ".json")
            publish_json(journal, record)
            replace_verified(new, target, sha, new_sha, digest)
            record["status"] = "completed"
            publish_json(journal, record)
            return record
