#!/usr/bin/env bash
set -euo pipefail
bin=./zig-out/bin/kokob
tmp=$(mktemp -d)
pid=
trap 'if [[ -n "$pid" ]]; then kill -KILL "$pid" 2>/dev/null || true; fi; rm -rf "$tmp"' EXIT
printf old > "$tmp/old"
printf new > "$tmp/new"
for boundary in blob-before-write blob-written blob-synced blob-linked blob-directory-synced wal-begin wal-operations wal-commit-written wal-committed catalog-published checkpoint-published image-published; do
  store="$tmp/$boundary"
  "$bin" init "$store"
  "$bin" put key "$tmp/old" "$store"
  KOKOB_CRASH_BOUNDARY="$boundary" "$bin" put key "$tmp/new" "$store" > "$tmp/log" 2>&1 &
  pid=$!
  for ((i=0;i<500;i++)); do
    if grep -q "KOKOB_BOUNDARY:$boundary" "$tmp/log" && [[ $(ps -o stat= -p "$pid") == T* ]]; then break; fi
    kill -0 "$pid" || { cat "$tmp/log"; exit 1; }
    sleep .02
  done
  grep -q "KOKOB_BOUNDARY:$boundary" "$tmp/log"
  [[ $(ps -o stat= -p "$pid") == T* ]]
  kill -KILL "$pid"
  status=0
  wait "$pid" || status=$?
  pid=
  [[ $status == 137 ]]
  "$bin" init "$store"
  "$bin" get key "$tmp/out" "$store"
  case "$boundary" in
    wal-committed|catalog-published|checkpoint-published|image-published) cmp "$tmp/new" "$tmp/out";;
    wal-commit-written) cmp -s "$tmp/new" "$tmp/out" || cmp "$tmp/old" "$tmp/out";;
    *) cmp "$tmp/old" "$tmp/out";;
  esac
  "$bin" verify "$store"
  echo "PASS $boundary"
done
