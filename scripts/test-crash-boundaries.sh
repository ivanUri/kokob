#!/usr/bin/env bash
set -euo pipefail

if [[ "$(uname -s)" != "Linux" ]]; then
  echo "SKIP: persistence-boundary crash matrix requires Linux crash hooks"
  exit 77
fi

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
  verify_status=0
  verify_json=$("$bin" verify --json "$store" 2> "$tmp/verify.err") || verify_status=$?
  if [[ "$verify_status" == 0 ]]; then
    printf '%s\n' "$verify_json" | grep -q '"status":"healthy"'
  elif [[ "$verify_status" == 4 ]]; then
    printf '%s\n' "$verify_json" | grep -q '"status":"degraded"'
    printf '%s\n' "$verify_json" | grep -q '"missing_objects":0'
    printf '%s\n' "$verify_json" | grep -q '"corrupt_objects":0'
    printf '%s\n' "$verify_json" | grep -q '"unexpected_entries":0'
    printf '%s\n' "$verify_json" | grep -q '"recovery_required":false'
    printf '%s\n' "$verify_json" | grep -Eq '"stale_temporary":[1-9]|"invalid_checkpoint_slots":[1-9]|"checkpoint_image_fallback":true'
  else
    echo "unexpected verify status $verify_status at $boundary" >&2
    cat "$tmp/verify.err" >&2
    exit 1
  fi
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


# Verify JSON exit states and prove that forensic verification is read-only.
healthy_store="$tmp/json-healthy"
"$bin" init "$healthy_store"
healthy_json=$("$bin" verify --json "$healthy_store")
printf '%s\n' "$healthy_json" | grep -q '"status":"healthy"'

recovery_store="$tmp/json-recovery"
"$bin" init "$recovery_store"
printf 'old-a' > "$tmp/json-old-a"
printf 'old-b' > "$tmp/json-old-b"
printf 'new-a' > "$tmp/json-new-a"
printf 'new-b' > "$tmp/json-new-b"
"$bin" put a "$tmp/json-old-a" "$recovery_store"
"$bin" put b "$tmp/json-old-b" "$recovery_store"
KOKOB_CRASH_BOUNDARY=wal-operations "$bin" crash-batch a "$tmp/json-new-a" b "$tmp/json-new-b" "$recovery_store" > "$tmp/json-crash.log" 2>&1 &
pid=$!
for ((i=0;i<500;i++)); do
  if grep -q 'KOKOB_BOUNDARY:wal-operations' "$tmp/json-crash.log" && [[ $(ps -o stat= -p "$pid") == T* ]]; then break; fi
  kill -0 "$pid" || { cat "$tmp/json-crash.log"; exit 1; }
  sleep .02
done
grep -q 'KOKOB_BOUNDARY:wal-operations' "$tmp/json-crash.log"
[[ $(ps -o stat= -p "$pid") == T* ]]
kill -KILL "$pid"
status=0
wait "$pid" || status=$?
pid=
[[ "$status" == 137 ]]
wal="$recovery_store/segments/segment-00000001.log"
before=$(sha256sum "$wal" | awk '{print $1}')
set +e
recovery_json=$("$bin" verify --json "$recovery_store" 2> "$tmp/json-verify.err")
verify_status=$?
set -e
after=$(sha256sum "$wal" | awk '{print $1}')
[[ "$verify_status" == 2 ]]
[[ "$before" == "$after" ]]
printf '%s\n' "$recovery_json" | grep -q '"status":"recovery_required"'
"$bin" init "$recovery_store"
repaired_json=$("$bin" verify --json "$recovery_store")
printf '%s\n' "$repaired_json" | grep -q '"status":"healthy"'

corrupt_store="$tmp/json-corrupt"
"$bin" init "$corrupt_store"
printf 'verify-corrupt' > "$tmp/json-corrupt-data"
"$bin" put corrupt "$tmp/json-corrupt-data" "$corrupt_store"
object=$(find "$corrupt_store/objects" -type f | grep -E '/[0-9a-f]{2}/[0-9a-f]{64}$' | head -n 1)
[[ -n "$object" ]]
printf X | dd of="$object" bs=1 seek=0 conv=notrunc status=none
set +e
corrupt_json=$("$bin" verify --json "$corrupt_store" 2> "$tmp/json-corrupt.err")
corrupt_status=$?
set -e
[[ "$corrupt_status" == 3 ]]
printf '%s\n' "$corrupt_json" | grep -q '"status":"corrupt"'
printf '%s\n' "$corrupt_json" | grep -q '"corrupt_objects":1'

# Invalid derived checkpoint slots fall back to WAL and report degraded status.
degraded_store="$tmp/json-degraded"
"$bin" init "$degraded_store"
printf 'invalid-checkpoint' > "$degraded_store/state/checkpoint-0.bin"
set +e
degraded_json=$("$bin" verify --json "$degraded_store" 2> "$tmp/json-degraded.err")
degraded_status=$?
set -e
[[ "$degraded_status" == 4 ]]
printf '%s\n' "$degraded_json" | grep -q '"status":"degraded"'
printf '%s\n' "$degraded_json" | grep -q '"invalid_checkpoint_slots":1'

echo "PASS JSON verify healthy/degraded/recovery_required/corrupt exit states and read-only behavior"


# Symlinked object entries and shard directories are diagnostics, never roots
# for file reads. The outside target must remain untouched.
symlink_store="$tmp/json-symlink-file"
"$bin" init "$symlink_store"
printf 'symlink-object' > "$tmp/symlink-data"
"$bin" put symlink "$tmp/symlink-data" "$symlink_store"
symlink_object=$(find "$symlink_store/objects" -type f | grep -E '/[0-9a-f]{2}/[0-9a-f]{64}$' | head -n 1)
[[ -n "$symlink_object" ]]
printf 'outside-target' > "$tmp/outside-target"
rm "$symlink_object"
ln -s "$tmp/outside-target" "$symlink_object"
set +e
symlink_json=$("$bin" verify --json "$symlink_store" 2> "$tmp/symlink.err")
symlink_status=$?
set -e
[[ "$symlink_status" == 3 ]]
printf '%s\n' "$symlink_json" | grep -q '"status":"corrupt"'
printf '%s\n' "$symlink_json" | grep -q '"unexpected_entries":1'
[[ "$(cat "$tmp/outside-target")" == "outside-target" ]]

symlink_shard_store="$tmp/json-symlink-shard"
"$bin" init "$symlink_shard_store"
"$bin" put symlink "$tmp/symlink-data" "$symlink_shard_store"
shard_object=$(find "$symlink_shard_store/objects" -type f | grep -E '/[0-9a-f]{2}/[0-9a-f]{64}$' | head -n 1)
[[ -n "$shard_object" ]]
shard_name=$(basename "$(dirname "$shard_object")")
mv "$symlink_shard_store/objects/$shard_name" "$tmp/outside-shard"
ln -s "$tmp/outside-shard" "$symlink_shard_store/objects/$shard_name"
set +e
shard_json=$("$bin" verify --json "$symlink_shard_store" 2> "$tmp/shard.err")
shard_status=$?
set -e
[[ "$shard_status" == 3 ]]
printf '%s\n' "$shard_json" | grep -q '"status":"corrupt"'
printf '%s\n' "$shard_json" | grep -q '"unexpected_entries":1'
echo "PASS object and shard symlinks are not followed"


symlink_objects_store="$tmp/json-symlink-objects-root"
"$bin" init "$symlink_objects_store"
"$bin" put symlink "$tmp/symlink-data" "$symlink_objects_store"
mv "$symlink_objects_store/objects" "$tmp/outside-objects"
ln -s "$tmp/outside-objects" "$symlink_objects_store/objects"
set +e
objects_root_json=$("$bin" verify --json "$symlink_objects_store" 2> "$tmp/objects-root.err")
objects_root_status=$?
set -e
[[ "$objects_root_status" == 3 ]]
printf '%s\n' "$objects_root_json" | grep -q '"status":"corrupt"'

symlink_segments_store="$tmp/json-symlink-segments-root"
"$bin" init "$symlink_segments_store"
mv "$symlink_segments_store/segments" "$tmp/outside-segments"
ln -s "$tmp/outside-segments" "$symlink_segments_store/segments"
set +e
segments_root_json=$("$bin" verify --json "$symlink_segments_store" 2> "$tmp/segments-root.err")
segments_root_status=$?
set -e
[[ "$segments_root_status" == 3 ]]
printf '%s\n' "$segments_root_json" | grep -q '"status":"corrupt"'
echo "PASS store namespace symlinks are classified as corruption without traversal"
