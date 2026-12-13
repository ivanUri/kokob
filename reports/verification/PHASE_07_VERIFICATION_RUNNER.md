# KokoB & BState — unified verification runner

Status: **PASS** for the implemented local profiles.

Commit `2c61ef4` adds `scripts/verify-all.py` and tests for the runner itself.
The runner records the tested commit, dirty worktree, host resources, tool
versions, command, exit code, duration, output, test summary and JSON output.
It uses the statuses PASS, FAIL, PARTIAL, BLOCKED and NOT_RUN.

Verified profiles on macOS 15.3 arm64 with Zig 0.17.1 and Python 3.15.2:

- `quick` — PASS, 7 cases.
- `correctness` — PASS, 13 cases.
- `benchmark` — PASS, 23 cases with metadata smoke count 1,000.
- Runner unit tests — PASS, 5/5.

The runner preserves exit code 77 as BLOCKED and never treats it as PASS. Its
default output is outside the repository at `/tmp/kokob-verify-all.json`.
Generated reports can be requested with `--output` and `--markdown-output`.

Linux crash execution remains a separate manual workflow. The runner records
Linux-only scripts as BLOCKED on macOS when they return exit 77.
