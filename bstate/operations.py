"""Serialized mutation coordinator for a trusted, exclusively managed backing tree."""
import hashlib
import os
import tempfile
import uuid
from pathlib import Path
from capture import capture_file
from durable import mkdir_durable, publish_json, sync_dir

class Coordinator:
    def __init__(self, store, root):
        self.store = store
        self.root = root
        self.directory = store.root.with_name(store.root.name + ".operations")
        mkdir_durable(self.directory)

    def mutate(self, target, kind, action):
        # Caller serializes all filesystem callbacks and holds store application lock.
        key = target.relative_to(self.root).as_posix()
        if any(p.is_symlink() for p in (target, *target.parents)):
            raise ValueError("symlink mutation")
        if not target.is_file() or target.stat().st_nlink != 1:
            raise ValueError("unsupported mutation target")
        operation = uuid.uuid4().hex
        with tempfile.TemporaryDirectory() as tmp:
            old = Path(tmp) / "before"
            sha, size, _ = capture_file(target, old, 1024**3)
            revision = self.store.call("put", "bstate", "file-" + hashlib.sha256(key.encode()).hexdigest(), str(old))["revision"]
        record = {"id": operation, "kind": kind, "path": key, "before": sha,
                  "size": size, "revision": revision, "status": "prepared"}
        journal = self.directory / (operation + ".json")
        publish_json(journal, record)
        # Failure leaves prepared intent; never automatically retry an uncertain mutation.
        result = action()
        sync_dir(target.parent)
        record["status"] = "completed"
        publish_json(journal, record)
        return result
