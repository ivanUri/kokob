import hashlib
import json
import os
import tempfile
import unittest
from pathlib import Path
from bstate import safe_path, digest
from recovery import resume

@unittest.skipIf(os.name == "nt", "requires directory fsync")
class ResumeTests(unittest.TestCase):
    def test_resume(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp).resolve()
            root = base / "workspace"
            root.mkdir()
            store_path = base / "store"
            journal = base / "store.rollback-test"
            journal.mkdir()
            states = {"before": {"a": b"old"}, "after": {"a": b"new", "b": b"added"},
                      "backup": {"a": b"new", "b": b"added"}}
            class Store:
                root = store_path
                def manifest(self, name):
                    return {k: {"sha256": hashlib.sha256(v).hexdigest()} for k,v in states[name].items()}
            def restore(store, name, out):
                out.mkdir()
                for k,v in states[name].items():
                    (out / k).write_bytes(v)
            (journal / "plan.json").write_text(json.dumps({"workspace": str(root), "before": "before", "after": "after", "backup": "backup"}))
            (root / "a").write_bytes(b"old")
            (root / "b").write_bytes(b"conflict")
            with self.assertRaises(ValueError):
                resume(Store(), journal, root, safe_path, digest, restore)
            self.assertEqual((root / "b").read_bytes(), b"conflict")
            (root / "b").write_bytes(b"added")
            resume(Store(), journal, root, safe_path, digest, restore)
            self.assertFalse((root / "b").exists())
            self.assertEqual((journal / "quarantine" / "b").read_bytes(), b"added")
            self.assertTrue((journal / "complete").exists())
