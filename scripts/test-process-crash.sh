#!/usr/bin/env bash
set -euo pipefail

bin="./zig-out/bin/kokob"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
store="$tmp/store"
printf 'stable-committed-payload\n' > "$tmp/stable.txt"
"$bin" init "$store"
"$bin" put stable "$tmp/stable.txt" "$store"

# Make the second put long enough that SIGKILL reliably interrupts a real
# process while it is reading/publishing an immutable object.
dd if=/dev/zero of="$tmp/large.bin" bs=1M count=256 status=none
set +e
python3 - "$bin" "$store" "$tmp/large.bin" <<'PY'
import subprocess
import sys

binary, store, source = sys.argv[1:]
child = subprocess.Popen([binary, "put", "interrupted", source, store])
try:
    child.wait(timeout=0.10)
except subprocess.TimeoutExpired:
    child.kill()
    child.wait()
    raise SystemExit(124)
raise SystemExit(child.returncode)
PY
kill_status=$?
set -e
# A normal exit is not evidence of crash recovery.
if [[ "$kill_status" -ne 124 && "$kill_status" -ne 137 ]]; then
  echo "unexpected child exit: $kill_status" >&2
  exit 1
fi

# Reopen after process death, validate WAL and every committed object.
"$bin" init "$store"
"$bin" verify "$store"
"$bin" get stable "$tmp/stable.out" "$store"
cmp "$tmp/stable.txt" "$tmp/stable.out"

# If the interrupted transaction committed before SIGKILL, its object must
# be complete and readable. Otherwise the key must remain absent.
if "$bin" get interrupted "$tmp/interrupted.out" "$store" 2>/dev/null; then
  cmp "$tmp/large.bin" "$tmp/interrupted.out"
fi
