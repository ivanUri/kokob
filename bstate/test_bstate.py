import os
from pathlib import Path
import tempfile
import unittest
from bstate import Store, checkpoint, diff, restore, safe_path

class Paths(unittest.TestCase):
    def test_invalid(self):
        for name in ("../x", "/x", "a/../x", "C:/x", "a\\b"):
            with self.assertRaises(ValueError):
                safe_path(name)

@unittest.skipUnless(os.environ.get("KOKOB_BIN"), "set KOKOB_BIN to built CLI")
class Roundtrip(unittest.TestCase):
    def test_workspace(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            ws = root / "workspace"
            ws.mkdir()
            (ws / "a").write_bytes(b"before")
            (ws / "deleted").write_bytes(b"old")
            (ws / "same").write_bytes(b"same")
            store_path = root / "store"
            store_path.mkdir()
            s = Store(os.environ["KOKOB_BIN"], store_path)
            checkpoint(s, ws, "before", None)
            (ws / "a").write_bytes(b"after")
            (ws / "deleted").unlink()
            (ws / "new").write_bytes(b"new")
            checkpoint(s, ws, "after", "before")
            a, b = s.manifest("before"), s.manifest("after")
            self.assertEqual(diff(a,b), {"added":["new"],"deleted":["deleted"],"modified":["a"]})
            self.assertEqual(a["same"], b["same"])
            out = root / "restored"
            restore(s, "before", out)
            self.assertEqual((out / "a").read_bytes(), b"before")
            self.assertEqual((out / "deleted").read_bytes(), b"old")
            self.assertFalse((out / "new").exists())
            self.assertEqual((ws / "a").read_bytes(), b"after")
            with self.assertRaises(FileExistsError):
                restore(s, "before", out)

if __name__ == "__main__":
    unittest.main()
