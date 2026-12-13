#!/usr/bin/env python3
"""Run reproducible KokoB and BState verification profiles.

The runner records real command results. It never turns skipped or blocked
checks into PASS and it leaves generated reports outside git by default.
"""

import argparse
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

try:
    import resource
except ImportError:
    resource = None


ROOT = Path(__file__).resolve().parents[1]
STATUS_VALUES = {"PASS", "FAIL", "PARTIAL", "BLOCKED", "NOT_RUN"}


def command_text(*command):
    try:
        return subprocess.check_output(command, cwd=ROOT, text=True, stderr=subprocess.DEVNULL).strip()
    except (OSError, subprocess.CalledProcessError):
        return None


def host_memory():
    if platform.system() == "Darwin":
        total = command_text("sysctl", "-n", "hw.memsize")
        return {"total_bytes": int(total) if total and total.isdigit() else None}
    if platform.system() == "Linux":
        values = {}
        try:
            for line in Path("/proc/meminfo").read_text(encoding="utf-8").splitlines():
                name, value = line.split(":", 1)
                values[name] = int(value.split()[0]) * 1024
            return {"total_bytes": values.get("MemTotal"), "available_bytes": values.get("MemAvailable")}
        except (OSError, ValueError):
            return {}
    return {}


def swap_info():
    if platform.system() == "Darwin":
        return {"raw": command_text("sysctl", "-n", "vm.swapusage")}
    if platform.system() == "Linux":
        try:
            return {"raw": Path("/proc/swaps").read_text(encoding="utf-8")}
        except OSError:
            return {"raw": None}
    return {"raw": None}


def git_info():
    status = command_text("git", "status", "--short") or ""
    return {
        "commit": command_text("git", "rev-parse", "HEAD"),
        "branch": command_text("git", "branch", "--show-current"),
        "dirty": bool(status),
        "status_short": status.splitlines(),
    }


def environment():
    usage = shutil.disk_usage(ROOT)
    return {
        "platform": platform.platform(),
        "system": platform.system(),
        "release": platform.release(),
        "machine": platform.machine(),
        "processor": platform.processor(),
        "logical_cpu_count": os.cpu_count(),
        "python": platform.python_version(),
        "zig": command_text("zig", "version"),
        "memory": host_memory(),
        "swap": swap_info(),
        "disk": {"total_bytes": usage.total, "used_bytes": usage.used, "free_bytes": usage.free},
        "rss_unit": "bytes" if platform.system() == "Darwin" else "kilobytes",
    }


def clip(value, limit=12000):
    if len(value) <= limit:
        return value
    return value[:limit] + "\n...[truncated]..."


def parse_test_summary(output):
    match = re.search(r"Ran\s+(\d+)\s+tests?", output)
    skipped = len(re.findall(r"(?:skipped|SKIP)", output, re.IGNORECASE))
    failures = re.search(r"FAILED \(([^)]*)\)", output)
    return {
        "tests": int(match.group(1)) if match else None,
        "skipped_mentions": skipped,
        "failure_summary": failures.group(1) if failures else None,
    }


def classify_returncode(returncode):
    if returncode == 0:
        return "PASS"
    if returncode == 77:
        return "BLOCKED"
    return "FAIL"


def run_case(name, command, *, cwd=ROOT, env=None, timeout=300, metadata=None):
    started = time.perf_counter()
    merged_env = os.environ.copy()
    if env:
        merged_env.update(env)
    try:
        result = subprocess.run(
            [str(value) for value in command],
            cwd=cwd,
            env=merged_env,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        status = classify_returncode(result.returncode)
        stdout = result.stdout or ""
        stderr = result.stderr or ""
        parsed = parse_test_summary(stdout + "\n" + stderr)
        json_output = None
        try:
            json_output = json.loads(stdout)
        except (json.JSONDecodeError, TypeError):
            pass
        return {
            "name": name,
            "status": status,
            "command": [str(value) for value in command],
            "cwd": str(cwd),
            "exit_code": result.returncode,
            "wall_seconds": time.perf_counter() - started,
            "stdout": clip(stdout),
            "stderr": clip(stderr),
            "test_summary": parsed,
            "json": json_output,
            "metadata": metadata or {},
        }
    except subprocess.TimeoutExpired as error:
        return {
            "name": name,
            "status": "FAIL",
            "command": [str(value) for value in command],
            "cwd": str(cwd),
            "exit_code": None,
            "wall_seconds": time.perf_counter() - started,
            "stdout": clip(error.stdout or ""),
            "stderr": clip((error.stderr or "") + "\ntimeout_seconds=" + str(timeout)),
            "test_summary": {},
            "json": None,
            "metadata": metadata or {},
        }
    except OSError as error:
        return {
            "name": name,
            "status": "FAIL",
            "command": [str(value) for value in command],
            "cwd": str(cwd),
            "exit_code": None,
            "wall_seconds": time.perf_counter() - started,
            "stdout": "",
            "stderr": f"{type(error).__name__}: {error}",
            "test_summary": {},
            "json": None,
            "metadata": metadata or {},
        }


def add_case(cases, name, command, **kwargs):
    result = run_case(name, command, **kwargs)
    cases.append(result)
    return result


def research_test_command(path):
    if path == "src/research/incremental_metadata.zig":
        return [
            "zig",
            "test",
            "--dep",
            "metadata_reclamation",
            f"-Mroot={path}",
            "-Mmetadata_reclamation=src/research/metadata_reclamation.zig",
        ]
    return ["zig", "test", path]


def build_cases(profile, args, cases, temporary):
    python = sys.executable
    binary = str((ROOT / "zig-out" / "bin" / "kokob").resolve())
    env = {"KOKOB_BIN": binary}

    add_case(cases, "architecture_guard", [python, "scripts/check-architecture.py"])
    add_case(cases, "core_debug_build", ["zig", "build"])
    add_case(cases, "core_release_build", ["zig", "build", "-Doptimize=ReleaseFast"])
    add_case(cases, "core_unit_tests", ["zig", "build", "test"])

    if profile in {"correctness", "integration", "benchmark", "full"}:
        add_case(cases, "zstd_build", ["zig", "build", "-Dzstd=true"])
        add_case(cases, "zstd_unit_tests", ["zig", "build", "test", "-Dzstd=true"])
        for label, path in (
            ("research_reclamation", "src/research/metadata_reclaim.zig"),
            ("research_incremental", "src/research/incremental_metadata.zig"),
            ("research_similarity", "src/research/similarity_index.zig"),
            ("research_dependency", "src/research/dependency_graph.zig"),
        ):
            add_case(cases, label, research_test_command(path))
        add_case(cases, "research_metadata_reclamation", research_test_command("src/research/metadata_reclamation.zig"))

    if profile in {"quick", "correctness", "integration", "benchmark", "full"}:
        add_case(cases, "bstate_native_build", ["zig", "build"], cwd=ROOT / "bstate")
        add_case(cases, "bstate_native_tests", ["zig", "build", "test"], cwd=ROOT / "bstate")

    if profile in {"integration", "benchmark", "full"}:
        add_case(cases, "c_abi_build", ["zig", "build", "-Dc-abi=true"])
        identity = temporary / "identity"
        add_case(cases, "c_abi_link", ["zig", "cc", "examples/identity.c", "-I", "zig-out/include", "zig-out/lib/libkokob_identity.a", "-o", identity])
        add_case(cases, "c_abi_runtime", [identity])
        add_case(cases, "a7_regression", [python, "scripts/test-a7-bundle.py", "--bin", binary])

    if profile in {"benchmark", "full"}:
        add_case(cases, "benchmark_build", ["zig", "build", "perf", "se-bench", "metadata-bench", "metadata-research-bench"])
        add_case(cases, "native_unique_benchmark", [python, "scripts/benchmark-native.py", "--bin", "./zig-out/bin/kokob-perf", "--files", "32", "--bytes", "8192"])
        add_case(cases, "native_duplicate_benchmark", [python, "scripts/benchmark-native.py", "--bin", "./zig-out/bin/kokob-perf", "--files", "32", "--bytes", "8192", "--duplicate-percent", "90"])
        system_output = temporary / "system.json"
        add_case(cases, "system_benchmark", [python, "scripts/benchmark-system.py", "--bin", binary, "--files", "32", "--rounds", "2", "--output", system_output])
        metadata_output = temporary / "metadata.json"
        add_case(cases, "metadata_benchmark", [python, "scripts/benchmark-metadata.py", "--counts", args.metadata_counts, "--batch-size", str(args.metadata_batch_size), "--output", metadata_output], timeout=args.metadata_timeout)
        add_case(cases, "metadata_research_benchmark", ["./zig-out/bin/kokob-metadata-research-bench", str(max(1000, int(args.metadata_counts.split(",")[0]))), str(args.metadata_batch_size)])
        add_case(cases, "se_smoke", ["./zig-out/bin/kokob-se-bench", "--bytes", "65536", "--versions", "8", "--edit-bytes", "128"])

    if profile == "full":
        add_case(cases, "crash_hooks_build", ["zig", "build", "-Dcrash-hooks=true"])
        add_case(cases, "cross_process_lock", ["bash", "scripts/test-cross-process-lock.sh"])
        add_case(cases, "process_crash", ["bash", "scripts/test-process-crash.sh"])
        for script in ("test-crash-boundaries.sh", "test-p1-crash.sh", "test-p2-crash.sh", "test-p3-crash.sh", "test-p4-crash.sh", "test-version-checkpoint-crash.sh"):
            add_case(cases, script.removesuffix(".sh"), ["bash", f"scripts/{script}"])


def overall_status(cases):
    statuses = {case["status"] for case in cases}
    if "FAIL" in statuses:
        return "FAIL"
    if not cases:
        return "NOT_RUN"
    if "BLOCKED" in statuses or "NOT_RUN" in statuses:
        return "PARTIAL"
    return "PASS"


def markdown_report(report):
    lines = [
        "# KokoB & BState verification",
        "",
        f"Status: **{report['status']}**",
        "",
        f"Commit: `{report['git']['commit']}`",
        f"Profile: `{report['profile']}`",
        "",
        "| Case | Status | Seconds | Exit |",
        "|---|---|---:|---:|",
    ]
    for case in report["cases"]:
        lines.append(f"| `{case['name']}` | {case['status']} | {case['wall_seconds']:.3f} | {case['exit_code']} |")
    lines.extend(["", "Blocked cases are reported as BLOCKED and are excluded from PASS claims.", ""])
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", choices=("quick", "correctness", "integration", "benchmark", "full"), default="quick")
    parser.add_argument("--output", default="/tmp/kokob-verify-all.json")
    parser.add_argument("--markdown-output", default=None)
    parser.add_argument("--metadata-counts", default="1000")
    parser.add_argument("--metadata-batch-size", type=int, default=128)
    parser.add_argument("--metadata-timeout", type=int, default=1200)
    args = parser.parse_args()
    if args.metadata_batch_size <= 0 or args.metadata_batch_size > 4096:
        parser.error("metadata batch size must be between 1 and 4096")

    with tempfile.TemporaryDirectory(prefix="kokob-verify-") as temporary_name:
        temporary = Path(temporary_name)
        cases = []
        build_cases(args.profile, args, cases, temporary)
        report = {
            "schema": "kokob.final-verification.v1",
            "status": overall_status(cases),
            "profile": args.profile,
            "timestamp": time.time(),
            "tested_commit": command_text("git", "rev-parse", "HEAD"),
            "git": git_info(),
            "environment": environment(),
            "build_configuration": {"profile": args.profile, "metadata_counts": args.metadata_counts, "metadata_batch_size": args.metadata_batch_size},
            "cases": cases,
            "blocked_items": [case["name"] for case in cases if case["status"] == "BLOCKED"],
            "failed_tests": [case["name"] for case in cases if case["status"] == "FAIL"],
            "skipped_tests": [case["name"] for case in cases if case["test_summary"].get("skipped_mentions")],
            "production_ready": False,
        }
        output = Path(args.output)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        if args.markdown_output:
            markdown = Path(args.markdown_output)
            markdown.parent.mkdir(parents=True, exist_ok=True)
            markdown.write_text(markdown_report(report), encoding="utf-8")
        print(json.dumps({"status": report["status"], "output": str(output), "cases": len(cases)}))
    return 0 if report["status"] in {"PASS", "PARTIAL"} else 1


if __name__ == "__main__":
    raise SystemExit(main())
