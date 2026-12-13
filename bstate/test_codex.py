import unittest
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).parent))
import codex


class CodexIntegrationTests(unittest.TestCase):
    def test_wrapper_builds_argv_without_shell_interpolation(self):
        command = codex.build_session_command(
            Path("/tmp/kokob"),
            Path("/tmp/store"),
            Path("/tmp/workspace"),
            Path("/tmp/codex"),
            ["exec", "prompt; do not run shell"],
        )
        self.assertEqual(command[:2], [sys.executable, str(codex.SESSION)])
        self.assertIn("--", command)
        self.assertEqual(command[-2:], ["exec", "prompt; do not run shell"])


if __name__ == "__main__":
    unittest.main()
