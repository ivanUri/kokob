"""BState: workspace checkpoints backed by KokoB's version CLI."""
import argparse
import fnmatch
import contextlib
import time
import uuid
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import refs
import managed
from durable import sync_dir, mkdir_durable, publish_json, replace_verified
from capture import capture_file, verify_inventory
from recovery import inspect as inspect_recovery, resume

NS = "bstate"
MANIFEST = "__bstate_manifest_v1"
EXCLUDED = {".git", ".bstate", ".kokob", "node_modules", ".zig-cache", "zig-out", "__pycache__", ".env"}
HEX = re.compile(r"[0-9a-f]{32}")

def digest(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()

def safe_path(name):
    parts = name.split("/")
    if any(not p or p in (".", "..") or ":" in p or "\\" in p or "\x00" in p for p in parts):
        raise ValueError("unsafe path: " + name)
    return Path(*parts)

def unique_pairs(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate manifest key")
        result[key] = value
    return result

class Store:
    def __init__(self, binary, root, native=None):
        self.binary = binary
        self.native = native
        self.root = root.resolve()
    def call(self, *args):
        result = subprocess.run([self.binary, "version", str(self.root), *args],
                                check=True, stdout=subprocess.PIPE)
        return json.loads(result.stdout) if result.stdout.strip() else None
    def ensure(self):
        if not self.root.exists():
            self.call("namespace", NS)
        elif self.root.is_dir() and not any(self.root.iterdir()):
            # A caller may provision an empty store directory before the first
            # command. Treat it like a missing store, while leaving non-empty
            # uninitialized/corrupt stores fail-closed below.
            self.call("namespace", NS)
        elif not any(x["name"] == NS for x in self.call("namespaces")):
            self.call("namespace", NS)
    def snapshots(self):
        return self.call("snapshots", NS)
    def manifest(self, name):
        snap = self.call("snapshot-info", NS, name)
        # Locate manifest by its stable object ID, not by the current head.
        obj = next(x["object"] for x in self.call("objects", NS) if x["name"] == MANIFEST)
        members = {x["revision"]: x["object"] for x in snap["items"]}
        objects = {x["name"]: x["object"] for x in self.call("objects", NS)}
        rev = next(x["revision"] for x in snap["items"] if x["object"] == obj)
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "manifest.json"
            self.call("get-revision", rev, str(p))
            if p.stat().st_size > 16 * 1024**2:
                raise ValueError("manifest too large")
            data = json.loads(p.read_bytes(), object_pairs_hook=unique_pairs)
        if data["version"] != 1 or data["name"] != name:
            raise ValueError("invalid manifest")
        if not isinstance(data["files"], dict) or len(data["files"]) > 500:
            raise ValueError("invalid manifest entries")
        used = {rev}
        for path, row in data["files"].items():
            safe_path(path)
            if not HEX.fullmatch(row["revision"]) or row["revision"] not in members:
                raise ValueError("manifest references nonmember revision")
            key = "file-" + hashlib.sha256(path.encode()).hexdigest()
            if row["revision"] in used or members[row["revision"]] != objects.get(key):
                raise ValueError("manifest object mismatch")
            used.add(row["revision"])
            if not re.fullmatch(r"[0-9a-f]{64}", row["sha256"]):
                raise ValueError("invalid digest")
        if used != set(members):
            raise ValueError("unexpected snapshot members")
        return data["files"]

@contextlib.contextmanager
def locked(store, root=None):
    lock = store.root.with_name(store.root.name + ".bstate-lock")
    lock.mkdir()
    try:
        if root is not None:
            identity = store.root.with_name(store.root.name + ".workspace")
            value = str(root.resolve())
            if identity.exists():
                if identity.read_text(encoding="utf-8") != value:
                    raise ValueError("store belongs to another workspace")
            else:
                with identity.open("x", encoding="utf-8") as f:
                    f.write(value)
        yield
    finally:
        lock.rmdir()

def scan(root, ignore=()):
    def fail(err):
        raise err
    for directory, dirs, files in os.walk(root, followlinks=False, onerror=fail):
        base = Path(directory)
        dirs[:] = sorted(d for d in dirs if d not in EXCLUDED and not (base / d).is_symlink())
        for name in sorted(files):
            p = base / name
            if name in EXCLUDED or name.startswith(".env.") or p.is_symlink():
                continue
            if not p.is_file():
                raise ValueError("unsupported file: " + str(p))
            path = p.relative_to(root).as_posix()
            if not any(fnmatch.fnmatchcase(path, pattern) for pattern in ignore):
                yield path, p

def checkpoint(store, root, name, base, ignore=(), max_files=500, max_bytes=1024**3):
    if not root.is_dir() or store.root == root or root in store.root.parents or store.root in root.parents:
        raise ValueError("workspace and store must be disjoint directories")
    if not 1 <= max_files <= 500 or max_bytes < 0:
        raise ValueError("invalid capture limits")
    store.ensure()
    if any(x["name"] == name for x in store.snapshots()):
        raise ValueError("checkpoint already exists")
    old = store.manifest(base) if base else {}
    rows = {}
    with tempfile.TemporaryDirectory() as tmp:
        stage = Path(tmp) / "payload"
        pending = []
        total = 0
        observed = {}
        for path, source in scan(root, ignore):
            if len(rows) >= max_files:
                raise ValueError("file limit exceeded")
            safe_path(path)
            stage = Path(tmp) / ("payload-" + str(len(rows)))
            sha, size, stamp = capture_file(source, stage, max_bytes - total)
            total += size
            observed[path] = stamp
            if path in old and old[path]["sha256"] == sha:
                rows[path] = old[path]
            else:
                key = "file-" + hashlib.sha256(path.encode()).hexdigest()
                if store.native:
                    pending.append((path, key, stage))
                    rows[path] = {"sha256": sha}
                else:
                    rev = store.call("put", NS, key, str(stage))["revision"]
                    rows[path] = {"revision": rev, "sha256": sha}
                    stage.unlink()
            if path in old and old[path]["sha256"] == sha:
                stage.unlink()
        if pending:
            # Bound argv and retain one SDK handle per batch.
            for start in range(0, len(pending), 32):
                batch = pending[start:start+32]
                args = [str(v) for _, key, file in batch for v in (key, file)]
                result = subprocess.run([store.native, str(store.root), *args], check=True, stdout=subprocess.PIPE, text=True)
                ids = result.stdout.splitlines()
                if len(ids) != len(batch) or not all(HEX.fullmatch(v) for v in ids):
                    raise ValueError("invalid native response")
                for (path, _, file), rev in zip(batch, ids):
                    rows[path]["revision"] = rev
                    file.unlink()
        verify_inventory(root, scan, ignore, observed)
        stage = Path(tmp) / "manifest.json"
        stage.write_text(json.dumps({"version": 1, "name": name, "files": rows, "consistency": "quiescent-validated", "atomic": False}, sort_keys=True), encoding="utf-8")
        manifest = store.call("put", NS, MANIFEST, str(stage))["revision"]
        # Explicit membership prevents failed or older captures leaking into a checkpoint.
        store.call("snapshot-set", NS, name, manifest, *(r["revision"] for r in rows.values()))
    return {"checkpoint": name, "files": len(rows), "consistency": "quiescent-validated", "atomic": False}

def diff(a, b):
    return {"added": sorted(b.keys() - a.keys()), "deleted": sorted(a.keys() - b.keys()),
            "modified": sorted(k for k in a.keys() & b.keys() if a[k]["sha256"] != b[k]["sha256"])}

def restore(store, name, output):
    rows = store.manifest(name)
    # Exclusive mkdir; never overwrite an existing workspace.
    output.mkdir(parents=False, exist_ok=False)
    try:
        for path, row in sorted(rows.items()):
            target = output / safe_path(path)
            target.parent.mkdir(parents=True, exist_ok=True)
            store.call("get-revision", row["revision"], str(target))
            if digest(target) != row["sha256"]:
                raise ValueError("restored digest mismatch: " + path)
    except BaseException:
        # Leave partial output for diagnosis; never recursively delete user files.
        raise
    return {"restored": len(rows), "output": str(output)}

def rollback_plan(store, root, before, after):
    old, expected = store.manifest(before), store.manifest(after)
    changes = diff(expected, old)
    conflicts = []
    for path in sorted(set(old) | set(expected)):
        target = root / safe_path(path)
        if any(p.is_symlink() for p in [target, *target.parents]):
            conflicts.append(path)
            continue
        actual = digest(target) if target.is_file() else None
        if (target.exists() and not target.is_file()) or actual != expected.get(path, {}).get("sha256"):
            conflicts.append(path)
    return {"changes": changes, "conflicts": conflicts}

def rollback(store, root, before, after, apply=False):
    plan = rollback_plan(store, root, before, after)
    if not apply or plan["conflicts"]:
        return plan
    # Preserve current state first; no automatic deletion of agent-created files.
    backup = "rollback-" + uuid.uuid4().hex
    checkpoint(store, root, backup, after)
    journal = store.root.with_name(store.root.name + ".rollback-" + backup)
    journal.mkdir()
    sync_dir(journal.parent)
    record = {"backup": backup, "before": before, "after": after,
              "workspace": str(root), "plan": plan}
    publish_json(journal / "plan.json", record)
    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp) / "restore"
        restore(store, before, out)
        if rollback_plan(store, root, before, after)["conflicts"]:
            raise ValueError("workspace changed after backup")
        expected = store.manifest(after)
        store_before = store.manifest(before)
        for path in plan["changes"]["added"] + plan["changes"]["modified"]:
            target = root / safe_path(path)
            if any(p.is_symlink() for p in [target, *target.parents]) or (digest(target) if target.is_file() else None) != expected.get(path, {}).get("sha256"):
                raise ValueError("file changed during rollback: " + path)
            replace_verified(out / safe_path(path), target,
                             expected.get(path, {}).get("sha256"),
                             store_before[path]["sha256"], digest)
        # Move agent-created files into a recoverable quarantine, not unlink.
        for path in plan["changes"]["deleted"]:
            target = root / safe_path(path)
            if any(p.is_symlink() for p in (target, *target.parents)) or digest(target) != expected[path]["sha256"]:
                raise ValueError("file changed during rollback: " + path)
            dest = journal / "quarantine" / safe_path(path)
            mkdir_durable(dest.parent)
            # Copy and verify before unlink; works across filesystems.
            with dest.open("xb") as f, target.open("rb") as src:
                shutil.copyfileobj(src, f)
                f.flush()
                os.fsync(f.fileno())
            if digest(dest) != expected[path]["sha256"] or digest(target) != expected[path]["sha256"]:
                raise ValueError("quarantine verification failed")
            sync_dir(dest.parent)
            target.unlink()
            sync_dir(target.parent)
    if rollback_plan(store, root, before, before)["conflicts"]:
        raise ValueError("rollback verification failed")
    for path in plan["changes"]["deleted"]:
        if (root / safe_path(path)).exists():
            raise ValueError("deleted path still present")
    publish_json(journal / "complete", {"verified": True})
    return {**plan, "backup": backup, "journal": str(journal)}

def main():
    p = argparse.ArgumentParser()
    p.add_argument("--bin", default="kokob")
    p.add_argument("--native", help="optional bstate-native executable")
    p.add_argument("--store", required=True, type=Path)
    sub = p.add_subparsers(dest="command", required=True)
    c = sub.add_parser("checkpoint")
    c.add_argument("workspace", type=Path)
    c.add_argument("name")
    c.add_argument("--base")
    c.add_argument("--ignore", action="append", default=[])
    c.add_argument("--max-files", type=int, default=500)
    c.add_argument("--max-bytes", type=int, default=1024**3)
    sub.add_parser("list")
    sub.add_parser("recover")
    sub.add_parser("sessions")
    sub.add_parser("refs")
    mw = sub.add_parser("write")
    mw.add_argument("workspace", type=Path)
    mw.add_argument("path")
    mw.add_argument("payload", type=Path)
    mw.add_argument("--expected", required=True)
    ref = sub.add_parser("ref-set")
    ref.add_argument("name")
    ref.add_argument("checkpoint")
    expected = ref.add_mutually_exclusive_group(required=True)
    expected.add_argument("--expected")
    expected.add_argument("--create", action="store_true")
    rr = sub.add_parser("resume")
    rr.add_argument("workspace", type=Path)
    rr.add_argument("journal", type=Path)
    rb = sub.add_parser("rollback")
    rb.add_argument("workspace", type=Path)
    rb.add_argument("before")
    rb.add_argument("after")
    rb.add_argument("--apply", action="store_true")
    h = sub.add_parser("history")
    h.add_argument("path")
    d = sub.add_parser("diff")
    d.add_argument("before")
    d.add_argument("after")
    e = sub.add_parser("restore")
    e.add_argument("name")
    e.add_argument("output", type=Path)
    a = p.parse_args()
    s = Store(a.bin, a.store, a.native)
    if a.command == "checkpoint":
        root = a.workspace.resolve()
        if root == s.root or root in s.root.parents or s.root in root.parents:
            raise ValueError("workspace and store must be disjoint")
        with locked(s, root):
            result = checkpoint(s, root, a.name, a.base, a.ignore, a.max_files, a.max_bytes)
    elif a.command == "rollback":
        root = a.workspace.resolve()
        if root == s.root or root in s.root.parents or s.root in root.parents:
            raise ValueError("workspace and store must be disjoint")
        with locked(s, root):
            result = rollback(s, root, a.before, a.after, a.apply)
    elif a.command == "history":
        safe_path(a.path)
        result = s.call("history", NS, "file-" + hashlib.sha256(a.path.encode()).hexdigest())
    elif a.command == "resume":
        root = a.workspace.resolve()
        if root == s.root or root in s.root.parents or s.root in root.parents:
            raise ValueError("workspace and store must be disjoint")
        with locked(s, root):
            result = resume(s, a.journal, root, safe_path, digest, restore)
    elif a.command == "write":
        result = managed.replace_file(s, a.workspace, a.path, a.payload, a.expected, safe_path, digest, locked)
    elif a.command == "refs":
        with locked(s):
            result = refs.read(s)
    elif a.command == "ref-set":
        with locked(s):
            result = refs.update(s, a.name, a.checkpoint, a.expected)
    elif a.command == "sessions":
        directory = s.root.with_name(s.root.name + ".sessions")
        result = [json.loads(p.read_text(encoding="utf-8")) for p in sorted(directory.glob("*.json")) if p.is_file() and not p.is_symlink()]
    elif a.command == "recover":
        with locked(s):
            result = inspect_recovery(s, safe_path, digest)
    elif a.command == "list":
        result = s.snapshots()
    elif a.command == "diff":
        result = diff(s.manifest(a.before), s.manifest(a.after))
    else:
        result = restore(s, a.name, a.output.absolute())
    print(json.dumps(result, indent=2))

if __name__ == "__main__":
    main()
