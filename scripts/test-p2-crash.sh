#!/usr/bin/env bash
# Linux only. Run after: zig build -Dcrash-hooks=true
set -euo pipefail
if [[ "$(uname -s)" != "Linux" ]]; then
  echo "SKIP: P2 crash matrix requires Linux crash hooks"
  exit 77
fi
bin=${KOKOB_BIN:-./zig-out/bin/kokob}
tmp=$(mktemp -d)
pid=
trap 'if [[ -n "$pid" ]]; then kill -KILL "$pid" 2>/dev/null || true; fi; rm -rf "$tmp"' EXIT
printf old > "$tmp/old"
printf newer > "$tmp/new"
for boundary in pack_file_synced pack_linked pack_directory_synced content_manifest_synced content_manifest_linked content_manifest_directory_synced wal-begin wal-operations wal-commit-written wal-committed catalog-published; do
  store="$tmp/$boundary"
  "$bin" version "$store" namespace demo
  "$bin" version "$store" put demo item "$tmp/old"
  "$bin" version "$store" snapshot demo original
  KOKOB_CRASH_BOUNDARY="$boundary" "$bin" version "$store" put demo item "$tmp/new" > "$tmp/log" 2>&1 &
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
  status=0
  wait "$pid" || status=$?
  pid=
  [[ "$status" == 137 ]]
  "$bin" init "$store"
  "$bin" version "$store" get demo item "$tmp/out"
  "$bin" version "$store" history demo item > "$tmp/history.json"
  code=0
  "$bin" verify --json "$store" > "$tmp/verify.json" || code=$?
  python3 - "$boundary" "$tmp" "$code" <<'PY'
import json,sys,pathlib
boundary, path, code = sys.argv[1], pathlib.Path(sys.argv[2]), int(sys.argv[3])
history = json.loads((path/"history.json").read_text())
r = json.loads((path/"verify.json").read_text())
out = (path/"out").read_bytes()
old, new = (path/"old").read_bytes(), (path/"new").read_bytes()
if boundary in ("wal-committed", "catalog-published"):
    assert out == new
elif boundary != "wal-commit-written":
    assert out == old
assert out in (old,new)
assert len(history) == (2 if out == new else 1), history
assert code in (0,4) and r["status"] == ("healthy" if code==0 else "degraded"), r
assert not any(r[k] for k in ("missing_objects","corrupt_objects","unexpected_entries","recovery_required")), r
assert r["version_revisions"] == len(history), r
assert r["unique_reachable"] == len(history), r
PY
  "$bin" version "$store" restore demo original
  "$bin" version "$store" get demo item "$tmp/out"
  cmp "$tmp/old" "$tmp/out"
  echo "PASS $boundary"
done
