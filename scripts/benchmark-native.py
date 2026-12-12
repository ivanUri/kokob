import argparse
import hashlib
import json
import pathlib
import random
import subprocess
import tempfile
import time

def run(binary, *args):
    start = time.perf_counter()
    result = subprocess.run([binary, *map(str, args)], check=True, capture_output=True, text=True)
    return {"seconds": time.perf_counter()-start, "metrics": json.loads(result.stdout)}

def main():
    p = argparse.ArgumentParser()
    p.add_argument("--bin", default="./zig-out/bin/kokob-perf")
    p.add_argument("--files", type=int, default=64)
    p.add_argument("--bytes", type=int, default=8192)
    p.add_argument("--duplicate-percent", type=int, default=0)
    p.add_argument("--seed", type=int, default=20261212)
    args = p.parse_args()
    if not 1 <= args.files <= 1000 or not 1 <= args.bytes <= 16*1024*1024 or not 0 <= args.duplicate_percent <= 100 or args.files*args.bytes > 1024**3:
        p.error("workload exceeds benchmark bounds")
    binary = str(pathlib.Path(args.bin).resolve())
    rng = random.Random(args.seed)
    with tempfile.TemporaryDirectory(prefix="kokob-native-") as tmp:
        root = pathlib.Path(tmp)
        store = root/"store"
        ingest, export, hashes = [], [], []
        common = rng.randbytes(args.bytes)
        for i in range(args.files):
            source, dest = root/f"in-{i}", root/f"out-{i}"
            data = common if i*100 < args.files*args.duplicate_percent else rng.randbytes(args.bytes)
            source.write_bytes(data)
            hashes.append(hashlib.sha256(data).digest())
            ingest.extend([f"key-{i}", source])
            export.extend([f"key-{i}", dest])
        phases = {"ingest": run(binary, "ingest", store, *ingest), "reopen": run(binary, "reopen", store), "export": run(binary, "export", store, *export), "plan": run(binary, "plan", store)}
        for i, digest in enumerate(hashes):
            if hashlib.sha256((root/f"out-{i}").read_bytes()).digest() != digest:
                raise RuntimeError(f"content mismatch: {i}")
        size = sum(f.stat().st_size for f in store.rglob("*") if f.is_file())
        print(json.dumps({"status":"pass","configuration":vars(args),"phases":phases,"store_bytes":size,"logical_bytes":args.files*args.bytes}, indent=2))

if __name__ == "__main__":
    main()
