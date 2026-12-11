#!/usr/bin/env python3
"""P1 reproducible CLI benchmark. Results are observations, not exit-gate proof."""
import argparse
import hashlib
import json
import os
import platform
import random
import shutil
import statistics
import subprocess
import tempfile
import time
from pathlib import Path

def sha(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()

def run(binary, args, work, allow_degraded=False):
    timing = work / "rss.txt"
    command = [str(binary), *map(str, args)]
    use_rss = platform.system() == "Linux" and Path("/usr/bin/time").is_file()
    if use_rss:
        command = ["/usr/bin/time", "-f", "%M", "-o", str(timing), *command]
    start = time.perf_counter()
    p = subprocess.run(command, capture_output=True, text=True)
    seconds = time.perf_counter() - start
    if p.returncode not in ([0, 4] if allow_degraded else [0]):
        raise RuntimeError(f"{args}: exit={p.returncode}: {p.stderr} {p.stdout}")
    rss = None
    if use_rss:
        try:
            rss = int(timing.read_text().strip().splitlines()[-1])
        except (ValueError, IndexError, OSError):
            pass
    return {"seconds": seconds, "peak_rss_kib": rss, "stdout": p.stdout}

def summary(samples):
    values = sorted(x["seconds"] for x in samples)
    def percentile(p):
        return values[min(len(values)-1, max(0, int((len(values)*p+99)//100)-1))]
    rss = [x["peak_rss_kib"] for x in samples if x["peak_rss_kib"] is not None]
    return {"samples": len(values), "median_seconds": statistics.median(values),
            "p95_seconds": percentile(95), "p99_seconds": percentile(99),
            "peak_rss_kib": max(rss, default=None)}

def version(cmd):
    try:
        return subprocess.check_output(cmd, text=True, stderr=subprocess.DEVNULL).strip()
    except (OSError, subprocess.CalledProcessError):
        return None

def dataset(work, mib, seed):
    rng = random.Random(seed)
    random_file, repeated, edited = (work / name for name in ("random", "repeated", "edited"))
    block = b"kokob-content-engine\n" * 4096
    with random_file.open("wb") as f, repeated.open("wb") as repeat:
        for _ in range(mib):
            f.write(rng.randbytes(1024*1024))
            repeat.write((block * (1024*1024 // len(block) + 1))[:1024*1024])
    with random_file.open("rb") as src, edited.open("wb") as dst:
        dst.write(b"inserted-version-prefix\n")
        shutil.copyfileobj(src, dst, 1024*1024)
    return [random_file, repeated, edited]

def disk_bytes(root):
    result = {}
    for directory in root.iterdir():
        if directory.is_dir():
            result[directory.name] = sum(p.stat().st_size for p in directory.rglob("*") if p.is_file())
    return result

def main():
    p = argparse.ArgumentParser()
    p.add_argument("--bin", default="./zig-out/bin/kokob")
    p.add_argument("--mib", nargs="+", type=int, default=[16, 64, 256])
    p.add_argument("--seed", type=int, default=20261212)
    p.add_argument("--rounds", type=int, default=3)
    p.add_argument("--zstd", action="store_true")
    p.add_argument("--rss-limit-mib", type=int)
    p.add_argument("--build-mode", default="unspecified")
    p.add_argument("--filesystem", default="unspecified")
    p.add_argument("--output", default="p1-benchmark.json")
    args = p.parse_args()
    if not all(0 < x < 1024 for x in args.mib) or args.rounds < 1:
        p.error("sizes must be 1..1023 MiB and rounds >= 1")
    binary = Path(args.bin).resolve()
    modes = ["put", "put-fixed", "put-chunked"] + (["put-zstd"] if args.zstd else [])
    report = {"commit": version(["git", "rev-parse", "HEAD"]), "zig": version(["zig", "version"]),
              "os": platform.platform(), "cpu": platform.processor(), "cpu_count": os.cpu_count(),
              "build_mode": args.build_mode, "filesystem": args.filesystem,
              "seed": args.seed, "rounds": args.rounds, "cache": "uncontrolled; not cold-cache evidence",
              "configuration": {"fixed_avg": 65536, "gear_min": 16384, "gear_avg": 65536,
                                "gear_max": 262144, "zstd_level": 3, "sync": "production"}, "cases": []}
    with tempfile.TemporaryDirectory(prefix="kokob-p1-") as tmp:
        work = Path(tmp)
        for mib in args.mib:
            inputs = dataset(work, mib, args.seed)
            hashes = {x.name: sha(x) for x in inputs}
            for mode in modes:
                stores = []
                for round_no in range(args.rounds):
                    root = work / f"store-{mib}-{mode}-{round_no}"
                    run(binary, ["init", root], work)
                    puts, gets, verifies = [], [], []
                    for source in inputs:
                        puts.append(run(binary, [mode, source.name, source, root], work))
                    # Multiple small objects, including repeated exact content.
                    small = work / "small"
                    for n in range(32):
                        small.write_bytes(f"small-{n%8}".encode())
                        puts.append(run(binary, [mode, f"small-{n}", small, root], work))
                    for source in inputs:
                        out = work / "restored"
                        gets.append(run(binary, ["get", source.name, out, root], work))
                        if sha(out) != hashes[source.name]:
                            raise RuntimeError("restored bytes mismatch")
                        out.unlink()
                    verified = run(binary, ["verify", "--json", root], work, allow_degraded=True)
                    metrics = json.loads(verified["stdout"])
                    if metrics["status"] not in ("healthy", "degraded") or any(metrics[x] for x in ("missing_objects", "corrupt_objects", "unexpected_entries")):
                        raise RuntimeError(f"integrity failure: {metrics}")
                    verifies.append(verified)
                    large_puts = puts[:len(inputs)]
                    total = sum(x.stat().st_size for x in inputs)
                    case = {"round": round_no, "ingest": summary(large_puts), "restore": summary(gets),
                            "small_ingest": summary(puts[len(inputs):]), "verify": summary(verifies),
                            "ingest_mib_per_s": total/1048576/sum(x["seconds"] for x in large_puts),
                            "restore_mib_per_s": total/1048576/sum(x["seconds"] for x in gets),
                            "disk_bytes": disk_bytes(root), "metrics": metrics}
                    if args.rss_limit_mib and mode != "put":
                        for group in ("ingest", "restore", "verify"):
                            rss = case[group]["peak_rss_kib"]
                            if rss is None or rss > args.rss_limit_mib*1024:
                                raise RuntimeError(f"RSS budget unavailable/exceeded: {group} {rss}")
                    stores.append(case)
                    shutil.rmtree(root)
                report["cases"].append({"mib": mib, "mode": mode, "rounds": stores})
    Path(args.output).write_text(json.dumps(report, indent=2)+"\n")
    print(args.output)

if __name__ == "__main__":
    main()
