# KokoB Implementation Status

**Last verified:** 2026-12-12 04:16 Asia/Ho_Chi_Minh  
**Branch:** `feature/p1-streaming-content-engine`  
**Base main SHA:** `a9b2050b49ae82dc34d7b69c98ea141bae300dc1`  
**Latest P1 code:** `a98cd2949b1c7542590a7457cfdd0507f2795f85` (UNVERIFIED).
**Last verified P0 PR head:** `b90f45f9101147fb4c5aaa72b9734df9784f76cd`  
**PR:** [#5 — P1 Content Engine](https://github.com/ivanUri/kokob/pull/5)  
**Toolchain:** Zig 0.17.1  
**P0 CI evidence:** [run 48878963858](https://github.com/ivanUri/kokob/actions/runs/48878963858) — all jobs PASS; P1 not checked.  
**Local build:** Not run in this execution environment; exact-head GitHub Actions is the build/test evidence.

## Overall status

**P0 Reliable Local Store: PASS and merged. P1 implementation pushed; verification deferred, exit gate OPEN.**

P0 is complete under the documented durability contract. P1 code is present on PR #5 and is not certified by P0 results.

## Core invariants

- The WAL is authoritative for committed mutations. Catalog and checkpoint images are derived state.
- Transactions are Begin → Operation* → Commit. The commit is durable before the next catalog generation is published.
- A partial write/sync poisons the writer; the store must be closed and reopened before another mutation.
- One exclusive writer is allowed. Multiple shared read-only views may coexist.
- Read-only verification never repairs, truncates, deletes or rewrites data.
- Resource limits and recovery failure behavior are explicit and bounded.

## P0 implementation

### WAL, transactions and recovery
- [x] Versioned record framing, bounded payload, CRC32 and SHA-256 chain.
- [x] Multi-segment WAL with monotonic sequence, footer sealing and cross-segment digest chain.
- [x] Begin/Operation*/Commit validation, transaction ID, operation count and operation digest.
- [x] Reserved bounded batches; maximum 4,096 operations and 60 MiB aggregate payload.
- [x] Writable recovery truncates a torn/incomplete final tail and never applies an uncommitted transaction.
- [x] Read-only open/verify preserves the final tail and reports `recovery_required`; it never repairs the store.
- [x] Multi-operation commit publishes the staged catalog in one state swap after durable commit.

### Checkpoints and durable publication
- [x] Alternating CRC-protected checkpoint slots anchored to WAL sequence, digest and counters.
- [x] Catalog checkpoint image tied to the exact WAL anchor.
- [x] Invalid checkpoint slots are counted and diagnosed; an older valid slot may be used.
- [x] Missing/corrupt/mismatched catalog image falls back to authoritative WAL replay and is reported separately from WAL corruption.
- [x] Atomic publication for immutable blobs, snapshots, checkpoint slots and catalog images.
- [x] Parent-directory sync is used where supported.
- [x] Windows directory metadata sync is explicitly unsupported and surfaced through `directory_sync_supported=false`; verification reports `degraded`.

### Integrity inventory
- [x] Independent WAL/replay equivalence validation.
- [x] Current catalog and named snapshot references are reachability roots.
- [x] Missing/corrupt reachable blobs are reported without aborting the rest of the inventory.
- [x] Corrupt orphan objects, malformed shard names, malformed object filenames, unexpected entries and symlinks are diagnosed.
- [x] Object/shard/segment namespace scans reject symlink entries rather than following them.
- [x] Zig atomic temporary files are classified as stale; verifier never deletes them.
- [x] Diagnostic storage is bounded to 128 entries and reports truncation.
- [x] Orphan classification is informational and never authorizes deletion.

### Fault model and crash testing
- [x] MemoryFault separates durable bytes from durable directory entries.
- [x] Seeded operation schedules target operation index and fault kind; before/after-effect outcomes are reproducible.
- [x] Models create/write/file sync/directory sync/rename/link/truncate/remove, namespace loss and crash restoration.
- [x] Real process-kill hooks cover blob publication, WAL, commit, checkpoint/image atomic publication, segment footer and rotation boundaries.
- [x] Multi-operation crash tests prove all-old/all-new visibility.
- [x] Production segment limit remains 64 MiB; 4 KiB is test-only under `-Dcrash-hooks=true`.

### CLI verification contract

`kokob verify --json [store]` is read-only and returns one of:

| Exit | Status | Meaning |
|---:|---|---|
| 0 | `healthy` | No integrity/recovery/degraded findings |
| 1 | `operational_error` | I/O, permission or operational failure |
| 2 | `recovery_required` | Recoverable final WAL tail; no repair performed |
| 3 | `corrupt` | Missing/corrupt reachable data, authoritative corruption or unexpected namespace entries |
| 4 | `degraded` | Stale temporary file, invalid derived checkpoint/fallback, or unsupported directory sync capability |

The report includes current/reachable/physical/orphan counts, missing/corrupt objects, stale temporary count, unexpected entries, incomplete transactions, invalid checkpoint slots, image fallback and directory-sync capability.

## Exact-head CI evidence

Run [48877414020](https://github.com/ivanUri/kokob/actions/runs/48877414020), verified code tree `a7c08b6d5e3f1d453b5d1d161468f024969c2970` (current branch tree is identical):

| Job | Result |
|---|---|
| Ubuntu build | PASS |
| Ubuntu unit tests | PASS |
| Ubuntu POSIX cross-process lock | PASS |
| Ubuntu process-kill recovery | PASS |
| Ubuntu deterministic persistence-boundary matrix | PASS |
| macOS build/unit tests | PASS |
| macOS POSIX cross-process lock | PASS |
| Windows build/unit tests | PASS |
| Windows `LockFileEx` cross-process lock | PASS |

Process-kill evidence is not power-loss evidence. The crash matrix currently runs on Linux; macOS/Windows have build/unit and cross-process lock coverage.

## Explicit policies and limitations

1. **Reachability roots:** current catalog plus named snapshots in the committed snapshot registry. Superseded historical WAL references are not roots and do not promise historical object restoration.
2. **Orphans:** physical objects outside current roots are reported only. No automatic deletion or garbage collection is implemented.
3. **Windows durability:** file sync remains available, but directory metadata flush is unsupported. No full namespace power-loss durability claim is made on Windows.
4. **Read-only verification:** never repairs. A final torn/incomplete WAL tail is `recovery_required`; a writable open performs recovery.
5. **Power loss:** process-kill tests prove process-crash recovery only, not sudden power-loss behavior.

## P1 status

See final P1 batch entry below for coverage, limits, and unrun verification commands.

## Follow-up hardening — 2026-12-12 04:23+07

- Last fully green CI: [48878638617](https://github.com/ivanUri/kokob/actions/runs/48878638617), code head `e7bedddfb068873963b0e598df1b15195c04518d`.
- `5508656` adds aggregate encoded mutation preflight before copying payloads or verifying blobs; regression uses repeated references to a shared 1 MiB input. Test type corrected in `cbf76ad`.
- `9d0f784` hashes the bytes actually returned by object get, rejects size changes, and verifies/syncs an existing duplicate on the same no-follow file handle.
- Latest code SHA: `cbf76adea7bd3f17420697a645787d2be7b0cfb1`. Latest changes are pushed, but exact-head CI has not yet been verified. Do not merge or certify this updated tree on the basis of the previous green run. The Windows directory-sync limitation remains.
- Resume: inspect exact-head CI, fix failures if any, merge PR #4 only on green; then audit existing P1 content code without repeating implemented primitives.


## P1 streaming content batch — 2026-12-12

- P0 merged into main at `a9b2050b49ae82dc34d7b69c98ea141bae300dc1` after all three platform jobs passed on PR head `b90f45f9101147fb4c5aaa72b9734df9784f76cd`, [CI 48878963858](https://github.com/ivanUri/kokob/actions/runs/48878963858).
- Branch: `feature/p1-streaming-content-engine`; code commit `fcf3f2cf7cfaa268a7b81a32a2f4ade18d3a5a07`.
- P1.1/P1.4 partial: bounded chunk-buffer writer with incremental SHA-256, write/finish/abort/deinit lifecycle, manifest entry cap enforced before publishing another chunk, putFile streaming, verified export via atomic replacement, verify without allocating the whole blob. Existing put/get convenience APIs share the same pipeline; get still intentionally allocates the returned blob.
- P1.4/P1.5/P1.6 partial: duplicate chunks are verified before reuse, pack reads refuse final symlinks, uncertain pack publication poisons the writer until reopen.
- Added tests for split writes, duplicate identity, cancellation without manifest, empty blob, file roundtrip and preserving the old export destination on missing chunk.
- Compatibility: existing v1 pack and manifest formats retained. A different chunk configuration for an already-published blob can still yield ManifestCollision; no automatic re-encoding or GC. Caller must serialize access; writer borrows Store and must deinit before Store deinit.
- Verification: new code and tests UNVERIFIED until CI reports results. Local build unavailable in this connector environment.
- Next: verify CI, fix regressions; implement bounded multi-record pack publication (currently one chunk per pack), robust index rebuild and alternate-config reuse policy; integrate chunked references with Engine WAL only after publication durability and migration semantics are defined. Then compression, metrics and RSS benchmarks. P1 remains OPEN.


## P1 implementation batch — 2026-12-12

**Status: IMPLEMENTED / UNVERIFIED for the implemented scope. P1 exit gate remains OPEN.** No build, test, CI polling or benchmark execution was performed in this batch, at the user's request. Do not infer a successful build from these commits.

- Branch: `feature/p1-streaming-content-engine`, PR [#5](https://github.com/ivanUri/kokob/pull/5). P0 merged at `a9b2050b49ae82dc34d7b69c98ea141bae300dc1`; P1 is not merged.
- `fcf3f2c`: streaming writer, incremental SHA-256, file import/export, cancellation and regression tests.
- `e27abc9`: immutable multi-record packs, atomic rotation, sealed envelope, index rebuild, positional reads, optional Zstandard.
- `eeba188`: Engine/WAL integration, mixed loose/packed snapshots, partial read and integrity metrics.
- `5658bc9`: manifest v2 with full chunk configuration, v1 decoding, typed blob boundaries, golden chunking vector, referenced/physical byte counters.
- `5e38b89`: Linux P1 process-kill script, mixed codec/rotation/missing-pack/corruption tests, deterministic CLI benchmark and CDC insertion test.
- Latest code `a98cd2949b1c7542590a7457cfdd0507f2795f85`: typed pack boundaries, canonical hex parser and explicit directory-sync barrier before committing packed references.

| Task | Implementation state | Remaining gate |
|---|---|---|
| P1.1 Streaming | Bounded writer; import/verify/export; finish/abort; convenience API | Runtime RSS, short-I/O and cancellation fault coverage |
| P1.2 Chunker | Fixed and gear v1; golden/split/insertion tests; versioned config | Measured fixed vs gear comparison; gear is not FastCDC |
| P1.3 Identity | Typed BlobId/ChunkId/PackId boundaries; logical SHA-256 unchanged | API review |
| P1.4 Chunk storage | Ordered manifest; first layout wins; reconstruction, range read, WAL ordering | Cross-version/crash evidence |
| P1.5 Pack storage | 16 MiB immutable batch packs; versioned header, SHA-256 seal, atomic rotation | Crash/corruption tests unrun |
| P1.6 Content index | Rebuildable locator index; offsets, stored/logical length, codec; duplicate verification | Scale/rebuild performance; no persisted checkpoint |
| P1.7 Compression | Optional system libzstd, threshold, level, savings, frame/size/digest validation | Pin distribution dependency; linked builds unverified |
| P1.8 Metrics | Verify JSON counters and ratios; benchmark script and RSS budget | Execute benchmark and report measured results |

Existing `put` stays loose; explicit `put-chunked`, `put-fixed`, `put-zstd` opt into packed ingestion. WAL/catalog keep canonical hex SHA-256. New reader accepts legacy v1 raw packs/manifests; older binaries cannot read new sealed packs/v2 manifests. Loose representation is preferred when present; fall back only on missing loose source, not corruption. Physical/orphan counts count representations; reachable counts distinct digests. Index rebuild fails closed on corrupt/missing packs, potentially returning a corrupt status/error name rather than complete per-blob diagnostics. Range reads authenticate touched chunks and manifest framing, not the complete blob.

Limits: 1 GiB blob, 65,536 manifest entries, 4 MiB logical chunk, 16 MiB pack, 1,048,576 unique index entries. RSS scales with index size, not measured. Abort may leave sealed orphan packs; never delete automatically. No persisted index checkpoint, GC, repack, automatic migration, multi-writer or power-loss certification. Windows namespace sync unsupported. Optional libzstd is not vendored/pinned; builds without `-Dzstd=true` reject compressed packs. Upstream reference https://facebook.github.io/zstd/doc/api_manual_latest.html. Default codec raw; packed algorithm gear_v1. No FastCDC equivalence or performance superiority claimed.

### Verification commands (run when user requests)
```sh
zig build
zig build test
zig build -Dzstd=true
zig build test -Dzstd=true
zig build -Dcrash-hooks=true
bash scripts/test-p1-crash.sh
zig build -Doptimize=ReleaseFast -Dzstd=true
python3 scripts/benchmark-p1.py --zstd --mib 16 64 256 --rounds 3 --build-mode ReleaseFast --filesystem <filesystem>
```
The Zstd commands require compatible system libzstd. Re-run P0 regression matrix. Record exact commit, OS/filesystem, linked codec version, throughput, latency, peak RSS and exact reconstruction; `--rss-limit-mib` enforces an explicit Linux budget. Cache is uncontrolled. No CI check until requested. Fix failures and merge only after verification; P1 exit gate remains OPEN.
