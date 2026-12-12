#!/usr/bin/env bash
# Linux only; build first with zig build -Dcrash-hooks=true.
set -euo pipefail
if [[ "$(uname -s)" != "Linux" ]]; then
  echo "SKIP: P1 crash matrix requires Linux crash hooks"
  exit 77
fi
bin=${KOKOB_BIN:-./zig-out/bin/kokob}
tmp=$(mktemp -d)
pid=
trap 'if [[ -n "$pid" ]]; then kill -KILL "$pid" 2>/dev/null || true; fi; rm -rf "$tmp"' EXIT
printf 'old content' > "$tmp/old"
printf 'new content with different digest' > "$tmp/new"
for boundary in pack_file_synced pack_linked pack_directory_synced pack_root_synced content_manifest_synced content_manifest_linked content_manifest_directory_synced content_root_synced wal-begin wal-operations wal-commit-written wal-committed catalog-published; do
  store="$tmp/$boundary"
  "$bin" init "$store"
  "$bin" put-chunked key "$tmp/old" "$store"
  KOKOB_CRASH_BOUNDARY="$boundary" "$bin" put-chunked key "$tmp/new" "$store" > "$tmp/log" 2>&1 &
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
  "$bin" get key "$tmp/out" "$store"
  case "$boundary" in
    wal-committed|catalog-published) cmp "$tmp/new" "$tmp/out";;
    wal-commit-written) cmp -s "$tmp/new" "$tmp/out" || cmp "$tmp/old" "$tmp/out";;
    *) cmp "$tmp/old" "$tmp/out";;
  esac
  code=0
  "$bin" verify --json "$store" > "$tmp/verify.json" || code=$?
  python3 - "$tmp/verify.json" "$code" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
code = int(sys.argv[2])
assert code in (0,4) and r["status"] == ("healthy" if code==0 else "degraded"), r
assert not any(r[k] for k in ("missing_objects","corrupt_objects","unexpected_entries","recovery_required")), r
if code == 4:
    assert r["stale_temporary"] or r["invalid_checkpoint_slots"] or r["checkpoint_image_fallback"] or not r["directory_sync_supported"], r
PY
  echo "PASS $boundary"
done
