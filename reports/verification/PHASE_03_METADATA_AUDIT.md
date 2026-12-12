# KokoB — BATCH 1 metadata staging audit

Status: **PARTIAL**

Implementation commit: `a6d9089` (`bench: measure metadata staging at scale`)

This batch adds an isolated native benchmark. It does not alter Core
publication, WAL authority, retention, pack lifecycle or experimental-format
defaults.

## Audit result

`Engine.commitOperations` stages a full `Catalog` clone for the first `put`
operation in a transaction. Version transactions use `State.stage`, which
copies the journal prefix and all version maps, and snapshot transactions clone
the snapshot registry. Publication still occurs only after WAL commit, and
failed verification/commit paths retain the existing atomicity behavior.

The benchmark exercises the public `Store.putBatch` path with unique metadata
keys and a 1024-object transaction batch. Each resulting store was verified
healthy, with the expected reference count and clone/transaction counters.

| Objects | Wall time | Child peak RSS | Transactions/clones | Catalog stage bytes | Verify |
|---:|---:|---:|---:|---:|---|
| 1,000 | 1.216 s | 11.9 MiB | 1 / 1 | 0 | healthy |
| 10,000 | 16.954 s | 108.1 MiB | 10 / 10 | 3,630,330 | healthy |
| 100,000 | 598.364 s | 922.4 MiB | 98 / 98 | 388,332,010 | healthy |

The benchmark itself is **PASS** for correctness and measurement. The
production optimization gate remains **BLOCKED/PARTIAL**: whole-map staging is
too expensive at 100k objects for an embedded Core default. No incremental
metadata structure was integrated based on this evidence alone.

## Verification commands

- `python3 scripts/check-architecture.py` — PASS, 0 violations.
- `zig build` — PASS.
- `zig build test` — PASS.
- `zig build -Doptimize=ReleaseFast` — PASS.
- `zig build metadata-bench` — PASS.
- `python3 -m py_compile scripts/benchmark-metadata.py` — PASS.
- Full metadata benchmark and post-run `kokob verify --json` — PASS for all
  three cases.

## Next gate

Compare the existing research-only incremental map and persistent reclamation
prototype against this baseline with randomized reference-map equivalence,
failed allocation/transaction tests, reopen/replay tests and measured memory.
Keep the prototype out of Core until it demonstrates equivalent correctness,
failure atomicity and acceptable allocation behavior.
