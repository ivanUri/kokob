import importlib.util
import json
from pathlib import Path
import unittest


SCRIPT = Path(__file__).with_name("verify-all.py")
SPEC = importlib.util.spec_from_file_location("verify_all", SCRIPT)
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class VerifyAllTests(unittest.TestCase):
    def test_classifies_blocked_exit(self):
        self.assertEqual(MODULE.classify_returncode(0), "PASS")
        self.assertEqual(MODULE.classify_returncode(77), "BLOCKED")
        self.assertEqual(MODULE.classify_returncode(1), "FAIL")

    def test_parses_test_summary(self):
        summary = MODULE.parse_test_summary("Ran 11 tests in 0.4s\nOK\n")
        self.assertEqual(summary["tests"], 11)
        self.assertIsNone(summary["failure_summary"])

    def test_overall_status_preserves_blocked(self):
        self.assertEqual(MODULE.overall_status([{"status": "PASS"}, {"status": "BLOCKED"}]), "PARTIAL")
        self.assertEqual(MODULE.overall_status([{"status": "FAIL"}]), "FAIL")

    def test_report_is_json_serializable(self):
        report = {"status": "PASS", "cases": [], "git": {"commit": "test"}}
        json.dumps(report)

    def test_research_module_is_run_directly(self):
        self.assertEqual(
            MODULE.research_test_command("src/research/incremental_metadata.zig"),
            ["zig", "test", "src/research/incremental_metadata.zig"],
        )


if __name__ == "__main__":
    unittest.main()
