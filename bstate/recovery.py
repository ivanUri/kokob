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
