import tempfile
import unittest
from pathlib import Path
from bstate import digest
from durable import replace_verified, publish_json
import json
import os

@unittest.skipIf(os.name == "nt", "directory fsync not supported")
class DurableTests(unittest.TestCase):
    def test_replace(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source, target = root / "source", root / "target"
            source.write_bytes(b"new")
            target.write_bytes(b"old")
            old, new = digest(target), digest(source)
            with self.assertRaises(ValueError):
                replace_verified(source, target, old, old, digest)
            self.assertEqual(digest(target), old)
            with self.assertRaises(ValueError):
                replace_verified(source, target, new, new, digest)
            self.assertEqual(digest(target), old)
            replace_verified(source, target, old, new, digest)
            self.assertEqual(digest(target), new)
            publish_json(root / "journal", {"verified": True})
            self.assertEqual(json.loads((root / "journal").read_text()), {"verified": True})
