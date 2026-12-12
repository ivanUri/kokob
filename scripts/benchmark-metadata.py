#!/usr/bin/env python3
"""Measure current production metadata staging without changing Core semantics.

The benchmark deliberately uses the public Engine path and unique catalog keys.
It records clone/staging counters and verifies every resulting store. It is an
audit harness, not an alternative metadata implementation.
"""

import argparse
import json
import os
import platform
import resource
import shutil
import subprocess
import tempfile
import time
from pathlib import Path


def rss_bytes(value):
    return int(value if platform.system() == "Darwin" else value * 1024)


def child_peak_rss():
    if not hasattr(resource, "RUSAGE_CHILDREN"):
        return None
    return rss_bytes(resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss)


def run_json(command):
    result = subprocess.run(command, check=True, capture_output=True, text=True)
    return json.loads(result.stdout)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--bench-bin", default="./zig-out/bin/kokob-metadata-bench")
    parser.add_argument("--verify-bin", default="./zig-out/bin/kokob")
    parser.add_argument("--counts", default="1000,10000,100000")
    parser.add_argument("--batch-size", type=int, default=128)
    parser.add_argument("--output", default="metadata-benchmark.json")
    args = parser.parse_args()
    counts = [int(value) for value in args.counts.split(",") if value]
    if not counts or any(value <= 0 for value in counts):
        parser.error("counts must contain positive integers")
    if args.batch_size <= 0 or args.batch_size > 4096:
        parser.error("batch-size must be between 1 and 4096")

    repo = Path(__file__).resolve().parents[1]
    payload = repo / "testdata" / "workspace" / "project.txt"
    if not payload.is_file():
        raise SystemExit(f"missing benchmark payload: {payload}")
    bench_bin = str(Path(args.bench_bin).resolve())
    verify_bin = str(Path(args.verify_bin).resolve())
    report = {
        "schema": "kokob.metadata-benchmark.v1",
        "status": "PASS",
        "commit": subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip(),
        "platform": platform.platform(),
        "python": platform.python_version(),
        "rss_unit": "bytes",
        "payload_bytes": payload.stat().st_size,
        "batch_size": args.batch_size,
        "cases": [],
    }

    with tempfile.TemporaryDirectory(prefix="kokob-metadata-") as temporary:
        for count in counts:
            root = Path(temporary) / f"store-{count}"
            start = time.perf_counter()
            runtime = run_json([bench_bin, str(root), str(payload), str(count), str(args.batch_size)])
            elapsed = time.perf_counter() - start
            verification = run_json([verify_bin, "verify", "--json", str(root)])
            healthy = verification.get("status") in ("healthy", "degraded") and not any(
                verification.get(key) for key in ("missing_objects", "corrupt_objects", "unexpected_entries", "recovery_required")
            )
            stats = runtime["runtime"]
            expected_transactions = (count + args.batch_size - 1) // args.batch_size
            case = {
                "objects": count,
                "wall_seconds": elapsed,
                "child_peak_rss_bytes": child_peak_rss(),
                "runtime": stats,
                "verification": {
                    "status": verification.get("status"),
                    "current_references": verification.get("current_references"),
                    "healthy": healthy,
                },
                "physical_bytes": sum(path.stat().st_size for path in root.rglob("*") if path.is_file()),
                "expected_transactions": expected_transactions,
                "transaction_count_matches": stats.get("commits") == expected_transactions,
                "catalog_clone_count_matches": stats.get("catalog_clones") == expected_transactions,
            }
            report["cases"].append(case)
            if not healthy or not case["transaction_count_matches"] or not case["catalog_clone_count_matches"]:
                report["status"] = "FAIL"
            shutil.rmtree(root)

    Path(args.output).write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(args.output)
    if report["status"] != "PASS":
        raise SystemExit(1)


if __name__ == "__main__":
    main()
