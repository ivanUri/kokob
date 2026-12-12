import os
import tempfile
import unittest
from pathlib import Path
from refs import read, update

@unittest.skipIf(os.name == "nt", "requires directory fsync")
class ReferenceTests(unittest.TestCase):
    def test_expected_head(self):
        with tempfile.TemporaryDirectory() as tmp:
            class Store:
                root = Path(tmp) / "store"
                def manifest(self, name):
                    if name not in ("a", "b"):
                        raise ValueError("unknown checkpoint")
                    return {}
            store = Store()
            update(store, "main", "a", None)
            with self.assertRaises(ValueError):
                update(store, "main", "b", None)
            with self.assertRaises(ValueError):
                update(store, "main", "missing", "a")
            update(store, "main", "b", "a")
            self.assertEqual(read(store)["heads"], {"main": "b"})
            self.assertEqual(len(read(store)["history"]), 2)
