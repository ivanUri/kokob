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
timeout --signal=KILL --kill-after=1s 0.10s "$bin" put interrupted "$tmp/large.bin" "$store"
kill_status=$?
set -e
# 0 means the operation won the race; 124/137 means timeout killed it.
if [[ "$kill_status" -ne 0 && "$kill_status" -ne 124 && "$kill_status" -ne 137 ]]; then
  echo "unexpected child exit: $kill_status" >&2
  exit 1
fi

# Reopen after process death, validate WAL and every committed object.
"$bin" verify "$store"
"$bin" get stable "$tmp/stable.out" "$store"
cmp "$tmp/stable.txt" "$tmp/stable.out"

# If the interrupted transaction committed before SIGKILL, its object must
# be complete and readable. Otherwise the key must remain absent.
if "$bin" get interrupted "$tmp/interrupted.out" "$store" 2>/dev/null; then
  cmp "$tmp/large.bin" "$tmp/interrupted.out"
fi
