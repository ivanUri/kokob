import tempfile
import unittest
from pathlib import Path
from capture import capture_file, verify_inventory
from bstate import scan

class CaptureTests(unittest.TestCase):
    def test_capture_and_drift(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "root"
            root.mkdir()
            source = root / "a"
            source.write_bytes(b"abc")
            dest = Path(tmp) / "copy"
            sha, size, stamp = capture_file(source, dest, 3)
            self.assertEqual(size, 3)
            self.assertEqual(dest.read_bytes(), b"abc")
            verify_inventory(root, scan, (), {"a": stamp})
            (root / "b").write_bytes(b"new")
            with self.assertRaises(ValueError):
                verify_inventory(root, scan, (), {"a": stamp})

    def test_budget(self):
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "a"
            source.write_bytes(b"abc")
            with self.assertRaises(ValueError):
                capture_file(source, Path(tmp) / "copy", 2)

if __name__ == "__main__":
    unittest.main()
