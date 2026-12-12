import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


@unittest.skipUnless(os.environ.get("KOKOB_BIN"), "set KOKOB_BIN to built CLI")
class SessionLifecycleTests(unittest.TestCase):
    def run_session(self, command):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            workspace = base / "workspace"
            workspace.mkdir()
            (workspace / "state.txt").write_text("before", encoding="utf-8")
            result = subprocess.run(
                [sys.executable, "session.py", "--bin", os.environ["KOKOB_BIN"],
                 "--store", str(base / "store"), "--workspace", str(workspace),
                 "--", *command],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertTrue(result.stdout, result.stderr)
            return result, json.loads(result.stdout)

    def test_successful_command_has_before_after_diff(self):
        result, record = self.run_session([
            sys.executable, "-c",
            "from pathlib import Path; Path('state.txt').write_text('after')",
        ])
        self.assertEqual(result.returncode, 0)
        self.assertEqual(record["status"], "completed")
        self.assertEqual(record["exit_code"], 0)
        self.assertEqual(record["diff"]["modified"], ["state.txt"])

    def test_failed_command_is_recorded_after_after_checkpoint(self):
        result, record = self.run_session([sys.executable, "-c", "raise SystemExit(7)"])
        self.assertEqual(result.returncode, 7)
        self.assertEqual(record["status"], "command-failed")
        self.assertEqual(record["exit_code"], 7)
        self.assertFalse(record["command_interrupted"])

    def test_signal_terminated_command_is_interrupted(self):
        result, record = self.run_session(["/bin/sh", "-c", "kill -TERM $$"])
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(record["status"], "command-interrupted")
        self.assertEqual(record["exit_code"], -15)
        self.assertTrue(record["command_interrupted"])


if __name__ == "__main__":
    unittest.main()
