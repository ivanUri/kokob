#!/usr/bin/env bash
# Linux, build -Dcrash-hooks=true first. No checkpoint before tested commit.
set -euo pipefail
if [[ "$(uname -s)" != "Linux" ]]; then
  echo "SKIP: P4 crash matrix requires Linux crash hooks"
  exit 77
fi
bin=${KOKOB_BIN:-./zig-out/bin/kokob}
tmp=$(mktemp -d)
pid=
trap 'if [[ -n "$pid" ]]; then kill -KILL "$pid" 2>/dev/null || true; fi; rm -rf "$tmp"' EXIT
printf old > "$tmp/old"
printf new > "$tmp/new"
for boundary in wal-begin wal-operations wal-commit-written wal-committed catalog-published; do
  store="$tmp/$boundary"
  "$bin" perf "$store" ingest 0 2 loose 1 a "$tmp/old" b "$tmp/old"
  KOKOB_CRASH_BOUNDARY="$boundary" "$bin" perf "$store" ingest 0 2 loose 1 a "$tmp/new" b "$tmp/new" > "$tmp/log" 2>&1 &
  pid=$!
  stopped=0
  for ((i=0;i<500;i++)); do
    state=$(ps -o stat= -p "$pid" 2>/dev/null || true)
    if grep -q "KOKOB_BOUNDARY:$boundary" "$tmp/log" && [[ "$state" == T* ]]; then stopped=1; break; fi
    if [[ -z "$state" || "$state" == Z* ]]; then cat "$tmp/log"; exit 1; fi
    sleep .02
  done
  [[ "$stopped" == 1 ]]
  kill -KILL "$pid"
  code=0; wait "$pid" || code=$?; pid=
  [[ "$code" == 137 ]]
  "$bin" init "$store"
  "$bin" get a "$tmp/a" "$store"
  "$bin" get b "$tmp/b" "$store"
  cmp "$tmp/a" "$tmp/b"
  case "$boundary" in
    wal-committed|catalog-published) cmp "$tmp/new" "$tmp/a";;
    wal-commit-written) cmp -s "$tmp/new" "$tmp/a" || cmp "$tmp/old" "$tmp/a";;
    *) cmp "$tmp/old" "$tmp/a";;
  esac
  "$bin" perf "$store" checkpoint
  code=0; "$bin" verify --json "$store" > "$tmp/verify.json" || code=$?
  python3 - "$tmp/verify.json" "$code" <<'PY'
import json,sys
r=json.load(open(sys.argv[1])); code=int(sys.argv[2])
assert code in (0,4) and r["status"]==("healthy" if code==0 else "degraded"),r
assert not any(r[k] for k in ("missing_objects","corrupt_objects","unexpected_entries","recovery_required")),r
assert r["current_references"]==2 and r["unique_reachable"]==1,r
PY
  echo "PASS $boundary"
done
