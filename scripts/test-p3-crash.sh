#!/usr/bin/env bash
# Linux only; zig build -Dcrash-hooks=true before invoking.
set -euo pipefail
if [[ "$(uname -s)" != "Linux" ]]; then
  echo "SKIP: P3 crash matrix requires Linux crash hooks"
  exit 77
fi
bin=${KOKOB_BIN:-./zig-out/bin/kokob}
tmp=$(mktemp -d)
pid=
trap 'if [[ -n "$pid" ]]; then kill -KILL "$pid" 2>/dev/null || true; fi; rm -rf "$tmp"' EXIT
printf 'old content' > "$tmp/old"
printf 'current content' > "$tmp/new"
printf 'invalid replacement' > "$tmp/wrong"
digest=$(python3 -c 'import hashlib,sys;print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$tmp/new")
token() { "$bin" maintenance "$1" "$2" | python3 -c 'import json,sys;x=json.load(sys.stdin)["token"];print(x if isinstance(x,str) else bytes(x).decode())'; }
stop_at() {
  local boundary=$1; shift
  KOKOB_CRASH_BOUNDARY="$boundary" "$bin" "$@" > "$tmp/log" 2>&1 &
  pid=$!
  local stopped=0
  for ((i=0;i<500;i++)); do
    state=$(ps -o stat= -p "$pid" 2>/dev/null || true)
    if grep -q "KOKOB_BOUNDARY:$boundary" "$tmp/log" && [[ "$state" == T* ]]; then stopped=1; break; fi
    if [[ -z "$state" || "$state" == Z* ]]; then cat "$tmp/log"; exit 1; fi
    sleep .02
  done
  [[ "$stopped" == 1 ]]
  kill -KILL "$pid"
  local status=0
  wait "$pid" || status=$?
  pid=
  [[ "$status" == 137 ]]
}
verify_live() {
  local store=$1
  "$bin" init "$store"
  "$bin" get key "$tmp/out" "$store"
  cmp "$tmp/new" "$tmp/out"
  local code=0
  "$bin" verify --json "$store" > "$tmp/verify.json" || code=$?
  python3 - "$tmp/verify.json" "$code" <<'PY'
import json,sys
r=json.load(open(sys.argv[1]))
code=int(sys.argv[2])
assert code in (0,4) and r["status"]==("healthy" if code==0 else "degraded"),r
assert not any(r[k] for k in ("missing_objects","corrupt_objects","unexpected_entries","recovery_required")),r
assert r["unique_reachable"]==1,r
PY
}
for mode in put put-chunked; do
  for boundary in maintenance_before_unlink maintenance_unlinked maintenance_unlink_synced; do
    store="$tmp/gc-$mode-$boundary"
    "$bin" "$mode" key "$tmp/old" "$store"
    "$bin" "$mode" key "$tmp/new" "$store"
    proof=$(token "$store" gc)
    stop_at "$boundary" maintenance "$store" gc --apply "$proof"
    verify_live "$store"
    proof=$(token "$store" gc)
    "$bin" maintenance "$store" gc --apply "$proof"
    verify_live "$store"
    echo "PASS $mode $boundary"
  done
done
for boundary in compact_pack_synced compact_pack_replaced compact_pack_directory_synced; do
  store="$tmp/$boundary"
  "$bin" put-chunked key "$tmp/old" "$store"
  "$bin" put-chunked key "$tmp/new" "$store"
  proof=$(token "$store" gc)
  "$bin" maintenance "$store" gc --apply "$proof"
  proof=$(token "$store" compact)
  stop_at "$boundary" maintenance "$store" compact --apply "$proof"
  verify_live "$store"
  proof=$(token "$store" compact)
  "$bin" maintenance "$store" compact --apply "$proof"
  verify_live "$store"
  echo "PASS $boundary"
done
for boundary in migration_packed_durable migration_loose_unlinked; do
  store="$tmp/$boundary"
  "$bin" put key "$tmp/new" "$store"
  stop_at "$boundary" maintenance "$store" migrate-blob "$digest" --apply --retire-loose
  verify_live "$store"
  echo "PASS $boundary"
done
for boundary in repair_blob_synced repair_blob_replaced; do
  store="$tmp/$boundary"
  "$bin" put key "$tmp/new" "$store"
  cp "$tmp/wrong" "$store/objects/${digest:0:2}/$digest"
  stop_at "$boundary" maintenance "$store" repair-blob "$digest" "$tmp/new" --apply
  if [[ "$boundary" == repair_blob_synced ]]; then
    # Before atomic replace, the old corrupt object must remain unchanged.
    cmp "$tmp/wrong" "$store/objects/${digest:0:2}/$digest"
  else
    verify_live "$store"
  fi
  "$bin" maintenance "$store" repair-blob "$digest" "$tmp/new" --apply
  verify_live "$store"
  echo "PASS $boundary"
done
for boundary in checkpoint-published image-published; do
  store="$tmp/repair-$boundary"
  "$bin" put key "$tmp/new" "$store"
  stop_at "$boundary" maintenance "$store" repair-checkpoints --apply
  verify_live "$store"
  "$bin" maintenance "$store" repair-checkpoints --apply
  verify_live "$store"
  echo "PASS repair $boundary"
done
