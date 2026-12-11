#!/usr/bin/env bash
set -euo pipefail
bin=./zig-out/bin/kokob
tmp=$(mktemp -d)
pid=
trap 'if [[ -n "$pid" ]]; then kill -KILL "$pid" 2>/dev/null || true; fi; rm -rf "$tmp"' EXIT
printf old > "$tmp/old"
printf new > "$tmp/new"
for boundary in blob-before-write blob-written blob-synced blob-linked blob-directory-synced wal-begin wal-operations wal-commit-written wal-committed catalog-published checkpoint-temp-written checkpoint-temp-synced checkpoint-renamed checkpoint-directory-synced checkpoint-published image-temp-written image-temp-synced image-renamed image-directory-synced image-published; do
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
    wal-committed|catalog-published|checkpoint-temp-written|checkpoint-temp-synced|checkpoint-renamed|checkpoint-directory-synced|checkpoint-published|image-temp-written|image-temp-synced|image-renamed|image-directory-synced|image-published) cmp "$tmp/new" "$tmp/out";;
    wal-commit-written) cmp -s "$tmp/new" "$tmp/out" || cmp "$tmp/old" "$tmp/out";;
    *) cmp "$tmp/old" "$tmp/out";;
  esac
  "$bin" verify "$store"
  echo "PASS $boundary"
done


# A process kill must never expose only part of a multi-operation commit.
for boundary in wal-begin wal-operations wal-commit-written wal-committed catalog-published; do
  store="$tmp/multi-$boundary"
  printf old-a > "$tmp/old-a"
  printf old-b > "$tmp/old-b"
  printf new-a > "$tmp/new-a"
  printf new-b > "$tmp/new-b"
  "$bin" init "$store"
  "$bin" put a "$tmp/old-a" "$store"
  "$bin" put b "$tmp/old-b" "$store"
  KOKOB_CRASH_BOUNDARY="$boundary" "$bin" crash-batch a "$tmp/new-a" b "$tmp/new-b" "$store" > "$tmp/log" 2>&1 &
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
  "$bin" get a "$tmp/a.out" "$store"
  "$bin" get b "$tmp/b.out" "$store"
  case "$boundary" in
    wal-begin|wal-operations)
      cmp "$tmp/old-a" "$tmp/a.out"
      cmp "$tmp/old-b" "$tmp/b.out";;
    wal-commit-written)
      if cmp -s "$tmp/new-a" "$tmp/a.out"; then
        cmp "$tmp/new-b" "$tmp/b.out"
      else
        cmp "$tmp/old-a" "$tmp/a.out"
        cmp "$tmp/old-b" "$tmp/b.out"
      fi;;
    *)
      cmp "$tmp/new-a" "$tmp/a.out"
      cmp "$tmp/new-b" "$tmp/b.out";;
  esac
  "$bin" verify "$store"
  echo "PASS multi-operation $boundary"
done

# The crash-hook build uses a reduced segment budget, so real CLI operations
# deterministically reach footer and next-segment namespace boundaries.
for boundary in segment-footer-written segment-footer-synced segment-file-created segment-directory-synced; do
  store="$tmp/rotation-$boundary"
  "$bin" init "$store"
  crashed=0
  candidate=
  for i in $(seq 1 100); do
    printf 'rotation-payload-%s\n' "$i" > "$tmp/rotation-data"
    KOKOB_CRASH_BOUNDARY="$boundary" "$bin" put "key-$i" "$tmp/rotation-data" "$store" > "$tmp/log" 2>&1 &
    pid=$!
    stopped=0
    for ((j=0;j<500;j++)); do
      state=$(ps -o stat= -p "$pid" 2>/dev/null || true)
      if grep -q "KOKOB_BOUNDARY:$boundary" "$tmp/log" && [[ "$state" == T* ]]; then stopped=1; break; fi
      if [[ -z "$state" || "$state" == Z* ]]; then
        wait "$pid" || true
        pid=
        break
      fi
      sleep .02
    done
    if [[ "$stopped" == 1 ]]; then
      candidate="key-$i"
      kill -KILL "$pid"
      status=0
      wait "$pid" || status=$?
      pid=
      [[ "$status" == 137 ]]
      crashed=1
      break
    fi
  done
  [[ "$crashed" == 1 ]] || { echo "rotation boundary not reached: $boundary" >&2; exit 1; }
  "$bin" init "$store"
  "$bin" verify "$store"
  if "$bin" get "$candidate" "$tmp/rotation.out" "$store" 2>/dev/null; then
    echo "uncommitted rotation candidate became visible: $candidate" >&2
    exit 1
  fi
  echo "PASS rotation $boundary"
done
