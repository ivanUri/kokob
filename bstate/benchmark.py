"""Synthetic workspace benchmark; run only against disposable stores."""
import argparse
import json
from pathlib import Path
import random
import tempfile
import time
from bstate import Store, checkpoint, restore, diff

def main():
    p = argparse.ArgumentParser()
    p.add_argument("--bin", required=True)
    p.add_argument("--native")
    p.add_argument("--files", type=int, default=100)
    p.add_argument("--bytes", type=int, default=4096)
    p.add_argument("--rounds", type=int, default=3)
    a = p.parse_args()
    if not 1 <= a.files <= 500 or not 1 <= a.bytes <= 1024**2 or not 1 <= a.rounds <= 20:
        p.error("invalid workload limits")
    rng = random.Random(42)
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        ws = root / "workspace"
        ws.mkdir()
        for i in range(a.files):
            (ws / str(i)).write_bytes(rng.randbytes(a.bytes))
        store = Store(a.bin, root / "store", a.native)
        previous = None
        samples = []
        for i in range(a.rounds):
            if i:
                (ws / str(i % a.files)).write_bytes(rng.randbytes(a.bytes))
            name = "round-" + str(i)
            start = time.perf_counter()
            checkpoint(store, ws, name, previous)
            elapsed = time.perf_counter() - start
            rows = store.manifest(name)
            old = store.manifest(previous) if previous else {}
            samples.append({"seconds": elapsed, "changes": diff(old, rows),
                            "reused_revisions": sum(old.get(k) == v for k,v in rows.items()),
                            "store_file_bytes": sum(f.stat().st_size for f in store.root.rglob("*") if f.is_file())})
            previous = name
        start = time.perf_counter()
        restore(store, previous, root / "restored")
        restore_seconds = time.perf_counter() - start
        print(json.dumps({"workload": vars(a), "samples": samples,
                          "restore_seconds": restore_seconds}, indent=2))

if __name__ == "__main__":
    main()
