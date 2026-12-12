#!/usr/bin/env python3
"""End-to-end KokoB/BState workload test with system measurements.

The workload is deterministic and disposable. The report contains correctness
assertions, workload statistics, storage metrics, and host/process telemetry.
It intentionally uses only the Python standard library.
"""

import argparse
import hashlib
import json
import os
import platform
import random
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

try:
    import resource
except ImportError:  # Windows
    resource = None

REPO = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO / "bstate"))

from bstate import Store, checkpoint, diff, restore  # noqa: E402


def cli_text(*args):
    try:
        return subprocess.check_output(args, text=True, stderr=subprocess.DEVNULL).strip()
    except (OSError, subprocess.CalledProcessError):
        return None


def sha256_file(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def tree_manifest(root):
    rows = {}
    for path in sorted(p for p in root.rglob("*") if p.is_file()):
        relative = path.relative_to(root).as_posix()
        rows[relative] = {"bytes": path.stat().st_size, "sha256": sha256_file(path)}
    return rows


def tree_bytes(rows):
    return sum(row["bytes"] for row in rows.values())


def tree_stats(root):
    files = [p for p in root.rglob("*") if p.is_file()]
    sizes = [p.stat().st_size for p in files]
    return {
        "files": len(files),
        "directories": sum(1 for p in root.rglob("*") if p.is_dir()),
        "logical_bytes": sum(sizes),
        "min_file_bytes": min(sizes, default=0),
        "max_file_bytes": max(sizes, default=0),
        "average_file_bytes": statistics.mean(sizes) if sizes else 0,
    }


def directory_bytes(root):
    return sum(path.stat().st_size for path in root.rglob("*") if path.is_file())


def disk_stats(path):
    usage = shutil.disk_usage(path)
    return {"total_bytes": usage.total, "used_bytes": usage.used, "free_bytes": usage.free}


def memory_stats():
    system = platform.system()
    if system == "Linux":
        values = {}
        try:
            for line in Path("/proc/meminfo").read_text().splitlines():
                key, value = line.split(":", 1)
                values[key] = int(value.strip().split()[0]) * 1024
            return {"total_bytes": values.get("MemTotal"), "available_bytes": values.get("MemAvailable")}
        except (OSError, ValueError):
            return {}
    if system == "Darwin":
        total = cli_text("sysctl", "-n", "hw.memsize")
        try:
            total_bytes = int(total)
        except (TypeError, ValueError):
            total_bytes = None
        available = None
        vm_stat = cli_text("vm_stat")
        if vm_stat:
            page_size = 4096
            page = cli_text("sysctl", "-n", "vm.pagesize")
            try:
                page_size = int(page)
            except (TypeError, ValueError):
                pass
            free_pages = 0
            for line in vm_stat.splitlines():
                if line.startswith(("Pages free", "Pages inactive", "Pages speculative")):
                    try:
                        free_pages += int(line.split(":", 1)[1].strip().rstrip(".").replace(".", ""))
                    except ValueError:
                        pass
            available = free_pages * page_size
        return {"total_bytes": total_bytes, "available_bytes": available}
    return {}


def system_info(work_root):
    info = {
        "platform": platform.platform(),
        "system": platform.system(),
        "release": platform.release(),
        "machine": platform.machine(),
        "processor": platform.processor(),
        "python": platform.python_version(),
        "zig": cli_text("zig", "version"),
        "git_commit": cli_text("git", "rev-parse", "HEAD"),
        "logical_cpu_count": os.cpu_count(),
        "load_average": list(os.getloadavg()) if hasattr(os, "getloadavg") else None,
        "memory": memory_stats(),
        "disk": disk_stats(work_root),
        "rss_unit": "bytes" if platform.system() == "Darwin" else "kilobytes",
    }
    return info


def usage_snapshot():
    parent_cpu = time.process_time()
    children = None
    if resource is not None and hasattr(resource, "RUSAGE_CHILDREN"):
        children = resource.getrusage(resource.RUSAGE_CHILDREN)
    return parent_cpu, children


def rss_bytes(value):
    if value is None:
        return None
    return int(value if platform.system() == "Darwin" else value * 1024)


def measure(label, fn):
    parent_before, child_before = usage_snapshot()
    start = time.perf_counter()
    result = fn()
    elapsed = time.perf_counter() - start
    parent_after, child_after = usage_snapshot()
    metrics = {"label": label, "wall_seconds": elapsed, "parent_cpu_seconds": parent_after - parent_before}
    if child_before is not None and child_after is not None:
        metrics.update({
            "child_user_cpu_seconds": child_after.ru_utime - child_before.ru_utime,
            "child_system_cpu_seconds": child_after.ru_stime - child_before.ru_stime,
            "child_peak_rss_bytes": rss_bytes(child_after.ru_maxrss),
        })
    return result, metrics


def create_dataset(root, count, min_bytes, max_bytes, seed):
    rng = random.Random(seed)
    shared = (b"KokoB shared content block\n" * 4096)[:max_bytes]
    for index in range(count):
        domain = root / f"domain-{index % 8:02d}" / f"shard-{index % 16:02d}"
        domain.mkdir(parents=True, exist_ok=True)
        if index % 10 == 0:
            size = min(max_bytes, max(min_bytes, 8192))
            payload = (shared * ((size + len(shared) - 1) // len(shared)))[:size]
        else:
            size = min_bytes + ((index * 7919) % max(1, max_bytes - min_bytes + 1))
            payload = rng.randbytes(size)
        (domain / f"object-{index:04d}.bin").write_bytes(payload)


def mutate_dataset(root, round_no, seed):
    files = sorted(p for p in root.rglob("*.bin") if p.is_file())
    if not files:
        raise AssertionError("dataset unexpectedly empty")
    target = files[round_no % len(files)]
    original_size = target.stat().st_size
    rng = random.Random(seed + round_no)
    target.write_bytes(rng.randbytes(original_size))
    if round_no == 1:
        extra = root / "domain-extra" / "shard-00" / "new-object.txt"
        extra.parent.mkdir(parents=True, exist_ok=True)
        extra.write_text("added during incremental checkpoint\n", encoding="utf-8")
    if round_no == 2 and len(files) > 2:
        files[-1].unlink()


def verify_restore(source, restored):
    expected = tree_manifest(source)
    actual = tree_manifest(restored)
    if expected != actual:
        missing = sorted(set(expected) - set(actual))[:5]
        extra = sorted(set(actual) - set(expected))[:5]
        raise AssertionError(f"restore mismatch: missing={missing}, extra={extra}")
    return {"files": len(actual), "logical_bytes": tree_bytes(actual), "content_match": True}


def run_verify(binary, store_root):
    command = [str(binary), "verify", "--json", str(store_root)]
    completed = subprocess.run(command, check=True, capture_output=True, text=True)
    result = json.loads(completed.stdout)
    if result.get("status") not in ("healthy", "degraded"):
        raise AssertionError(f"verify status: {result}")
    for key in ("missing_objects", "corrupt_objects", "unexpected_entries", "recovery_required"):
        if result.get(key):
            raise AssertionError(f"verify {key}: {result}")
    return result


def run(args):
    binary = Path(args.bin).resolve()
    if not binary.is_file():
        raise FileNotFoundError(binary)
    temp_root = Path(tempfile.mkdtemp(prefix="kokob-system-"))
    report = {
        "status": "fail",
        "configuration": vars(args),
        "phases": [],
        "rounds": [],
    }
    try:
        workspace = temp_root / "workspace"
        store_root = temp_root / "store"
        workspace.mkdir()
        create_dataset(workspace, args.files, args.min_bytes, args.max_bytes, args.seed)
        report["system_before"] = system_info(temp_root)
        report["dataset_initial"] = tree_stats(workspace)
        report["dataset_initial"]["sha256"] = hashlib.sha256(
            json.dumps(tree_manifest(workspace), sort_keys=True).encode()
        ).hexdigest()

        store = Store(binary, store_root)
        previous = None
        for round_no in range(args.rounds):
            if round_no:
                mutate_dataset(workspace, round_no, args.seed)
            name = f"round-{round_no}"
            before = store.manifest(previous) if previous else {}
            expected = tree_manifest(workspace)

            result, phase = measure(
                f"checkpoint-{round_no}",
                lambda name=name, previous=previous: checkpoint(store, workspace, name, previous, max_files=500),
            )
            rows = store.manifest(name)
            if set(rows) != set(expected):
                raise AssertionError(f"manifest file set mismatch in {name}")
            changes = diff(before, rows)
            reused = sum(before.get(path) == row for path, row in rows.items())
            phase.update({
                "files": len(rows),
                "logical_bytes": tree_bytes(expected),
                "throughput_mib_per_second": tree_bytes(expected) / 1048576 / max(phase["wall_seconds"], 1e-12),
                "reused_revisions": reused,
                "store_bytes": directory_bytes(store_root),
                "changes": {key: len(value) for key, value in changes.items()},
            })
            report["phases"].append(phase)
            report["rounds"].append({"name": name, "changes": changes, "reused_revisions": reused})
            previous = name

        restored = temp_root / "restored"
        restore_result, restore_phase = measure(
            "restore-final", lambda: restore(store, previous, restored)
        )
        restore_phase.update(verify_restore(workspace, restored))
        restore_phase["throughput_mib_per_second"] = restore_phase["logical_bytes"] / 1048576 / max(restore_phase["wall_seconds"], 1e-12)
        report["phases"].append(restore_phase)
        report["restore"] = restore_result

        verify_result, verify_phase = measure("verify-store", lambda: run_verify(binary, store_root))
        report["phases"].append(verify_phase)
        report["verify"] = verify_result
        report["store_bytes_final"] = directory_bytes(store_root)
        report["system_after"] = system_info(temp_root)
        report["status"] = "pass"
    except Exception as error:
        report["error"] = {"type": type(error).__name__, "message": str(error)}
        raise
    finally:
        output = Path(args.output)
        output.parent.mkdir(parents=True, exist_ok=True)
        if args.keep_workdir:
            report["workdir"] = str(temp_root)
        else:
            shutil.rmtree(temp_root, ignore_errors=True)
        output.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bin", default="./zig-out/bin/kokob")
    parser.add_argument("--files", type=int, default=128)
    parser.add_argument("--min-bytes", type=int, default=256)
    parser.add_argument("--max-bytes", type=int, default=16384)
    parser.add_argument("--rounds", type=int, default=4)
    parser.add_argument("--seed", type=int, default=20261212)
    parser.add_argument("--output", default="system-benchmark.json")
    parser.add_argument("--keep-workdir", action="store_true")
    args = parser.parse_args()
    if not 1 <= args.files <= 500 or not 1 <= args.min_bytes <= args.max_bytes <= 1024 * 1024:
        parser.error("files must be 1..500 and byte limits must be valid")
    if not 1 <= args.rounds <= 20:
        parser.error("rounds must be 1..20")
    try:
        report = run(args)
    except Exception:
        print(f"FAIL: report written to {args.output}", file=sys.stderr)
        return 1
    print(json.dumps({
        "status": report["status"],
        "output": args.output,
        "dataset": report["dataset_initial"],
        "phase_seconds": {phase["label"]: phase["wall_seconds"] for phase in report["phases"]},
        "store_bytes_final": report["store_bytes_final"],
        "verify_status": report["verify"]["status"],
    }, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
