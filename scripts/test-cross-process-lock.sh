#!/usr/bin/env bash
set -euo pipefail

bin="./zig-out/bin/kokob"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
store="$tmp/store"
"$bin" init "$store"

# Python's flock uses the same POSIX advisory lock primitive as Zig's
# std.Io.File.lock. Keep it in a separate process and prove a second KokoB
# writer blocks until the first process releases the lock.
python3 - "$bin" "$store" "$tmp" <<'PY'
import os
import pathlib
import subprocess
import sys
import time

binary, store, temp = sys.argv[1:]
lock_path = os.path.join(store, "state", "writer.lock")
ready = os.path.join(temp, "lock-held")
release = os.path.join(temp, "release-lock")
holder_code = r"""
import fcntl, pathlib, sys, time
lock_path, ready, release = sys.argv[1:]
with open(lock_path, "r+b", buffering=0) as handle:
    fcntl.flock(handle.fileno(), fcntl.LOCK_EX)
    pathlib.Path(ready).write_text("ready")
    while not pathlib.Path(release).exists():
        time.sleep(0.01)
"""
holder = subprocess.Popen([sys.executable, "-c", holder_code, lock_path, ready, release])
writer = None
try:
    deadline = time.monotonic() + 10
    while not os.path.exists(ready):
        if holder.poll() is not None:
            raise RuntimeError(f"lock holder exited early: {holder.returncode}")
        if time.monotonic() > deadline:
            raise TimeoutError("lock holder did not acquire the lock")
        time.sleep(0.01)

    writer = subprocess.Popen([binary, "init", store], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    try:
        writer.wait(timeout=0.35)
        raise RuntimeError(f"second writer did not block (exit={writer.returncode})")
    except subprocess.TimeoutExpired:
        pass

    pathlib.Path(release).touch()
    holder.wait(timeout=10)
    writer.wait(timeout=10)
    if holder.returncode != 0:
        raise RuntimeError(f"lock holder failed: {holder.returncode}")
    if writer.returncode != 0:
        detail = writer.stderr.read().decode(errors="replace")
        raise RuntimeError(f"writer failed after lock release ({writer.returncode}): {detail}")
finally:
    pathlib.Path(release).touch()
    if holder.poll() is None:
        holder.terminate()
        holder.wait(timeout=5)
    if writer is not None and writer.poll() is None:
        writer.terminate()
        writer.wait(timeout=5)
PY
