"""Run an explicit agent command between checkpoints; no shell interpolation."""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import time
import uuid

def main():
    p = argparse.ArgumentParser()
    p.add_argument("--bin", default="kokob")
    p.add_argument("--store", required=True)
    p.add_argument("--workspace", required=True, type=Path)
    p.add_argument("command", nargs=argparse.REMAINDER)
    a = p.parse_args()
    command = a.command[1:] if a.command[:1] == ["--"] else a.command
    if not command:
        p.error("agent command required")
    prefix = [sys.executable, str(Path(__file__).with_name("bstate.py")),
              "--bin", a.bin, "--store", a.store]
    session = uuid.uuid4().hex
    before, after = session + "-before", session + "-after"
    def capture(name, *extra):
        start = time.perf_counter()
        subprocess.run(prefix + ["checkpoint", str(a.workspace), name, *extra], check=True)
        return time.perf_counter() - start
    first = capture(before)
    status = subprocess.run(command, cwd=a.workspace).returncode
    second = capture(after, "--base", before)
    print(json.dumps({"before": before, "after": after, "agent_exit": status,
                      "capture_before_seconds": first, "capture_after_seconds": second}))
    subprocess.run(prefix + ["diff", before, after], check=True)
    return status

if __name__ == "__main__":
    sys.exit(main())
