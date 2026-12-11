# KokoB Implementation Status

**Last verified:** 2026-12-12 04:16 Asia/Ho_Chi_Minh  
**Branch:** `feature/p0-reliable-local-store-exit-gate`  
**Base main SHA:** `b00cb6b01139bb53cdbb060edba5c8bc39feb4f5`  
**Latest follow-up code head:** `cbf76adea7bd3f17420697a645787d2be7b0cfb1` (CI pending).
**Verified code head:** `a7c08b6d5e3f1d453b5d1d161468f024969c2970` (the current tree is identical; the two later commits only added and removed temporary test diagnostics)  
**PR:** [#4 — P0: harden integrity diagnostics and persistence crash boundaries](https://github.com/ivanUri/kokob/pull/4)  
**Toolchain:** Zig 0.17.1  
**CI evidence:** [run 48877414020](https://github.com/ivanUri/kokob/actions/runs/48877414020) — all jobs PASS.  
**Local build:** Not run in this execution environment; exact-head GitHub Actions is the build/test evidence.

## Overall status

**P0 Reliable Local Store: PASS and merged. P1 streaming batch: CI pending.**

P0 is complete under the explicitly documented platform durability contract. No P1 code was added in this execution batch. Existing partial P1 work remains separate and is not certified by the P0 result.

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

P1 work exists in earlier commits (including partial streaming/chunking/manifest/pack primitives), but it remains incomplete and was not extended in this batch. P0 is now verified; P1 can proceed as a separate implementation phase without treating its existing partial modules as complete.

## Next action

Merge PR #4 after reviewing the final diff. Then continue P1 from its own implementation handoff and verify the existing partial content primitives before adding more features.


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
