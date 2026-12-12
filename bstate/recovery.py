"""Read-only recovery diagnostics for existing rollback journals."""
import json
from pathlib import Path

def inspect(store, safe_path, digest):
    result = []
    for journal in sorted(store.root.parent.glob(store.root.name + ".rollback-*")):
        if not journal.is_dir() or journal.is_symlink():
            continue
        try:
            record = json.loads((journal / "plan.json").read_text(encoding="utf-8"))
            root = Path(record["workspace"])
            before = store.manifest(record["before"])
            after = store.manifest(record["after"])
            backup = store.manifest(record["backup"])
            if any(backup.get(k, {}).get("sha256") != v["sha256"] for k, v in after.items()):
                raise ValueError("backup does not match expected state")
            entries = []
            for key in sorted(before.keys() | after.keys()):
                old = before.get(key, {}).get("sha256")
                expected = after.get(key, {}).get("sha256")
                if old == expected:
                    continue
                path = root / safe_path(key)
                if any(p.is_symlink() for p in (path, *path.parents)) or (path.exists() and not path.is_file()):
                    state = "conflict"
                else:
                    actual = digest(path) if path.is_file() else None
                    state = "restored" if actual == old else "pending" if actual == expected else "conflict"
                quarantine = journal / "quarantine" / safe_path(key)
                evidence = None
                if old is None:
                    evidence = quarantine.is_file() and not any(p.is_symlink() for p in (quarantine, *quarantine.parents)) and digest(quarantine) == expected
                entries.append({"path": key, "state": state, "quarantine_verified": evidence})
            result.append({"journal": str(journal), "backup": record["backup"],
                           "complete_marker": (journal / "complete").is_file(), "entries": entries})
        except Exception as exc:
            result.append({"journal": str(journal), "error": str(exc)})
    return result


def resume(store, journal, root, safe_path, digest, restore):
    """Resume only an explicitly selected incomplete journal in a quiescent workspace."""
    import tempfile
    from durable import replace_verified, publish_json, sync_dir
    journal = journal.absolute()
    if journal.parent != store.root.parent or not journal.name.startswith(store.root.name + ".rollback-"):
        raise ValueError("journal outside store scope")
    if any(p.is_symlink() for p in (journal, *journal.parents)):
        raise ValueError("symlink journal")
    if (journal / "complete").exists():
        raise ValueError("journal already complete")
    record = json.loads((journal / "plan.json").read_text(encoding="utf-8"))
    if Path(record["workspace"]) != root:
        raise ValueError("workspace mismatch")
    before, after, backup = (store.manifest(record[k]) for k in ("before", "after", "backup"))
    def actual(path):
        if any(p.is_symlink() for p in (path, *path.parents)) or (path.exists() and not path.is_file()):
            raise ValueError("unsafe path: " + str(path))
        return digest(path) if path.is_file() else None
    keys = sorted(before.keys() | after.keys())
    for key in keys:
        old = before.get(key, {}).get("sha256")
        expected = after.get(key, {}).get("sha256")
        if backup.get(key, {}).get("sha256") != expected:
            raise ValueError("backup mismatch: " + key)
        if actual(root / safe_path(key)) not in (old, expected):
            raise ValueError("recovery conflict: " + key)
    with tempfile.TemporaryDirectory() as tmp:
        base = Path(tmp)
        restore(store, record["before"], base / "before")
        restore(store, record["backup"], base / "backup")
        for key in keys:
            old = before.get(key, {}).get("sha256")
            expected = after.get(key, {}).get("sha256")
            target = root / safe_path(key)
            current = actual(target)
            if current not in (old, expected):
                raise ValueError("recovery conflict: " + key)
            if old is None:
                dest = journal / "quarantine" / safe_path(key)
                saved = actual(dest)
                if saved is None:
                    replace_verified(base / "backup" / safe_path(key), dest, None, expected, digest)
                elif saved != expected:
                    raise ValueError("invalid quarantine: " + key)
                if current is not None:
                    if actual(target) != expected:
                        raise ValueError("target changed: " + key)
                    target.unlink()
                    sync_dir(target.parent)
            elif current != old:
                replace_verified(base / "before" / safe_path(key), target, expected, old, digest)
        for key in keys:
            if actual(root / safe_path(key)) != before.get(key, {}).get("sha256"):
                raise ValueError("final verification failed: " + key)
        publish_json(journal / "complete", {"verified": True, "resumed": True})
    return {"journal": str(journal), "verified": True}
