"""Run an explicit agent command between checkpoints; no shell interpolation."""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import time
import uuid
from durable import mkdir_durable, publish_json
from bstate import Store, locked, checkpoint, diff

def main():
    p = argparse.ArgumentParser()
    p.add_argument("--bin", default="kokob")
    p.add_argument("--store", required=True)
    p.add_argument("--workspace", required=True, type=Path)
    p.add_argument("command", nargs=argparse.REMAINDER)
    a = p.parse_args()
    command = a.command[1:] if a.command[:1] == ["--"] else a.command
    if not command:
        p.error("command required")
    store = Store(a.bin, Path(a.store))
    root = a.workspace.resolve()
    if root == store.root or root in store.root.parents or store.root in root.parents:
        raise ValueError("workspace and store must be disjoint")
    session = uuid.uuid4().hex
    before, after = session + "-before", session + "-after"
    directory = store.root.with_name(store.root.name + ".sessions")
    with locked(store, root):
        mkdir_durable(directory)
        journal = directory / (session + ".json")
        record = {"id": session, "before": before, "after": after,
                  "workspace": str(root), "status": "capturing-before"}
        publish_json(journal, record)
        try:
            start = time.perf_counter()
            checkpoint(store, root, before, None)
            record["capture_before_seconds"] = time.perf_counter() - start
            record["status"] = "running"
            publish_json(journal, record)
            status = subprocess.run(command, cwd=root).returncode
            record.update(status="capturing-after", exit_code=status,
                          command_interrupted=status < 0)
            publish_json(journal, record)
            start = time.perf_counter()
            checkpoint(store, root, after, before)
            record["capture_after_seconds"] = time.perf_counter() - start
            record["status"] = ("completed" if status == 0 else
                                 "command-interrupted" if status < 0 else
                                 "command-failed")
            publish_json(journal, record)
        except BaseException:
            record["interrupted_phase"] = record["status"]
            record["status"] = "interrupted"
            publish_json(journal, record)
            raise
        print(json.dumps({**record, "diff": diff(store.manifest(before), store.manifest(after))}))
    return status

if __name__ == "__main__":
    sys.exit(main())
