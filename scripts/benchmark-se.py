#!/usr/bin/env python3
"""Bounded synthetic storage efficiency comparison; not a Core throughput test."""
import argparse
import hashlib
import json
import random
import shutil
import subprocess
import tempfile
import time
from pathlib import Path

def main():
    p = argparse.ArgumentParser()
    p.add_argument("--bytes", type=int, default=262144)
    p.add_argument("--versions", type=int, default=30)
    p.add_argument("--edit-bytes", type=int, default=100)
    p.add_argument("--git", action="store_true")
    args = p.parse_args()
    if not (1 <= args.edit_bytes <= args.bytes <= 4194304 and 2 <= args.versions <= 200 and args.bytes * args.versions <= 268435456):
        p.error("workload exceeds bounds")
    rng = random.Random(20261212)
    data = rng.randbytes(args.bytes)
    seen = set()
    unique = 0
    delta = len(data)
    start = time.perf_counter()
    with tempfile.TemporaryDirectory(prefix="kokob-se-") as tmp:
        root = Path(tmp)
        git = shutil.which("git") if args.git else None
        if args.git and not git:
            p.error("git not found")
        def run(*cmd):
            subprocess.run([git, *cmd], cwd=root, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        if git:
            run("init", "-q")
            run("config", "user.name", "Benchmark")
            run("config", "user.email", "benchmark@example.invalid")
            run("config", "commit.gpgsign", "false")
        for i in range(args.versions):
            if i:
                pos = rng.randrange(len(data)-args.edit_bytes+1)
                new = data[:pos]+rng.randbytes(args.edit_bytes)+data[pos+args.edit_bytes:]
                prefix = 0
                while prefix < len(data) and data[prefix] == new[prefix]:
                    prefix += 1
                suffix = 0
                while suffix < len(data)-prefix and data[-1-suffix] == new[-1-suffix]:
                    suffix += 1
                delta += min(len(new),80+len(new)-prefix-suffix)
                data = new
            for off in range(0,len(data),65536):
                chunk = data[off:off+65536]
                key = hashlib.sha256(chunk).digest()
                if key not in seen:
                    seen.add(key)
                    unique += len(chunk)
            if git:
                (root/"data.bin").write_bytes(data)
                run("add","data.bin")
                run("commit","-qm",str(i))
        result = {"logical_bytes":args.bytes*args.versions,"fixed_chunk_unique_payload_bytes":unique,"adjacent_blob_delta_model_bytes":delta,"versions":args.versions,"elapsed_seconds":time.perf_counter()-start}
        if git:
            run("gc")
            run("fsck","--full")
            result["git_directory_bytes"] = sum(f.stat().st_size for f in (root/".git").rglob("*") if f.is_file())
        print(json.dumps(result,indent=2))
if __name__ == "__main__":
    main()
