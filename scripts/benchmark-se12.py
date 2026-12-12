#!/usr/bin/env python3
"""Run the standalone SE11/SE12 comparison and emit one JSON report.

The native report measures raw logical bytes, fixed/gear CDC unique payload,
and authenticated prefix/KOD1 delta bytes. Optional --zstd delegates the
existing production-path benchmark to report an observed Zstd store size;
this script never enables an experimental format in Core.
"""
import argparse
import json
import os
import platform
import subprocess
import tempfile
from pathlib import Path


def run(command, cwd):
    return subprocess.run(command, cwd=cwd, check=True, capture_output=True, text=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", default=".")
    parser.add_argument("--bench-bin", default="zig-out/bin/kokob-se-bench")
    parser.add_argument("--kokob-bin", default="zig-out/bin/kokob")
    parser.add_argument("--bytes", type=int, default=256 * 1024)
    parser.add_argument("--versions", type=int, default=30)
    parser.add_argument("--edit-bytes", type=int, default=100)
    parser.add_argument("--zstd", action="store_true")
    parser.add_argument("--zstd-mib", type=int, default=1)
    parser.add_argument("--output", default="se12-comparison.json")
    args = parser.parse_args()

    root = Path(args.root).resolve()
    bench = (root / args.bench_bin).resolve()
    if not bench.is_file():
        run(["zig", "build", "se-bench"], root)
    native = json.loads(run([str(bench), "--bytes", str(args.bytes), "--versions", str(args.versions), "--edit-bytes", str(args.edit_bytes)], root).stdout)
    report = {
        "status": "pass",
        "commit": run(["git", "rev-parse", "HEAD"], root).stdout.strip(),
        "zig": run(["zig", "version"], root).stdout.strip(),
        "platform": platform.platform(),
        "native": native,
        "zstd": {"status": "not-run", "reason": "pass --zstd to invoke the existing optional Zstd benchmark"},
        "production_formats_enabled": False,
    }
    if args.zstd:
        binary = (root / args.kokob_bin).resolve()
        if not binary.is_file():
            raise SystemExit(f"missing {binary}; build the optional Zstd binary first")
        with tempfile.TemporaryDirectory(prefix="kokob-se12-") as temp:
            output = Path(temp) / "p1.json"
            run(["python3", "scripts/benchmark-p1.py", "--bin", str(binary), "--mib", str(args.zstd_mib), "--rounds", "1", "--zstd", "--output", str(output)], root)
            p1 = json.loads(output.read_text())
        zstd_cases = [case for case in p1["cases"] if case["mode"] == "put-zstd"]
        report["zstd"] = {
            "status": "pass",
            "source": "scripts/benchmark-p1.py",
            "cases": zstd_cases,
        }
    Path(args.output).write_text(json.dumps(report, indent=2) + "\n")
    print(args.output)


if __name__ == "__main__":
    main()
