#!/usr/bin/env bash
set -euo pipefail

bin="./zig-out/bin/kokob"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
store="$tmp/store"
"$bin" init "$store"

# Hold the exact lock file from a separate process. A second writer must wait.
(
  flock -x 9
  : > "$tmp/lock-held"
  sleep 2
) 9>"$store/state/writer.lock" &
locker_pid=$!

for _ in $(seq 1 100); do
  [[ -f "$tmp/lock-held" ]] && break
  sleep 0.02
done
[[ -f "$tmp/lock-held" ]] || { echo "lock holder failed to acquire lock" >&2; exit 1; }

set +e
timeout --signal=TERM 0.25s "$bin" init "$store"
status=$?
set -e
if [[ "$status" -ne 124 && "$status" -ne 137 ]]; then
  echo "writer did not block on cross-process lock (exit=$status)" >&2
  kill "$locker_pid" 2>/dev/null || true
  exit 1
fi

wait "$locker_pid"
"$bin" init "$store"
