#!/usr/bin/env bash
# Linux only; build -Dcrash-hooks=true first. Shadow file is never authoritative.
set -euo pipefail
if [[ "$(uname -s)" != "Linux" ]]; then
  echo "SKIP: version checkpoint crash matrix requires Linux crash hooks"
  exit 77
fi
bin=${KOKOB_BIN:-./zig-out/bin/kokob}
tmp=$(mktemp -d)
pid=
trap 'if [[ -n "$pid" ]]; then kill -KILL "$pid" 2>/dev/null || true; fi; rm -rf "$tmp"' EXIT
printf 'committed payload' > "$tmp/input"
for boundary in version_checkpoint_written version_checkpoint_synced version_checkpoint_replaced version_checkpoint_directory_synced; do
  store="$tmp/$boundary"
  "$bin" version "$store" namespace demo
  "$bin" version "$store" put demo item "$tmp/input"
  "$bin" perf "$store" version-checkpoint-create --apply
  KOKOB_CRASH_BOUNDARY="$boundary" "$bin" perf "$store" version-checkpoint-create --apply > "$tmp/log" 2>&1 &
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
  "$bin" version "$store" get demo item "$tmp/out"
  cmp "$tmp/input" "$tmp/out"
  code=0; "$bin" perf "$store" version-checkpoint-inspect > "$tmp/shadow.json" || code=$?
  python3 - "$boundary" "$tmp/shadow.json" "$code" <<'PY'
import json,sys
boundary,path,code=sys.argv[1],sys.argv[2],int(sys.argv[3])
r=json.load(open(path))
assert r["recovery_source"]=="wal",r
if boundary in ("version_checkpoint_replaced","version_checkpoint_directory_synced"):
    assert code==0 and r["status"]=="matched",r
else:
    assert code!=0 and r["status"]=="stale",r
PY
  "$bin" perf "$store" version-checkpoint-create --apply
  "$bin" perf "$store" version-checkpoint-inspect
  echo "PASS $boundary"
done
