# KokoB Roadmap

Current integration: P0–P4 merged into main; P1–P4 UNVERIFIED. [Current code-first queue and verification blockers](NEXT_WORK.md). Checked items mean implemented source, not tested, except explicitly dated P0 evidence.

The roadmap is use-case neutral. It prioritizes correctness and a stable general-purpose storage contract before application integrations.

## Phase 0 — Design baseline
- [x] General-purpose, domain-neutral product definition.
- [x] Separate logical object, revision, content and physical identities.
- [x] Define Store, Namespace, Object, Blob, Revision, Snapshot, Tag and Transaction.
- [x] Define layered architecture and module boundaries.
- [ ] Finalize key encoding, metadata representation and deletion semantics.
- [ ] Finalize binary format and durability decisions.

## Phase 1 — Reliable local store

**Exit gate: PASS — 2026-12-12.** Verified under the documented platform durability contract. Exact-head PR run 48877414020 passes Linux/macOS/Windows build and unit tests; cross-process lock tests pass on all three OS; Linux process-kill and deterministic crash matrix pass.

### WAL, transactions and recovery
- [x] Versioned binary record framing (64-byte header, bounded payload, CRC32 and SHA-256 chain).
- [x] Append-only multi-segment WAL with footer sealing, global sequence and cross-segment hash chain.
- [x] Begin / Operation* / Commit protocol; commit digest and operation count validation.
- [x] Transaction reservation accounts for every operation frame and prevents transaction rotation across segments.
- [x] Bounded multi-operation LogStore.commitBatch API (maximum 4,096 operations, payload budget bounded by segment size).
- [x] Public Engine.transact mutation API for replace-state, put-reference and snapshot mutations.
- [x] Engine stages the complete next catalog before WAL commit and publishes it with one state swap after durable commit.
- [x] Failed/partial writes poison the writer; reopen is required before another mutation.
- [x] Recovery ignores incomplete transaction tails and never applies an uncommitted transaction.
- [x] Read-only open/verify preserves a torn or incomplete final WAL tail, reports `recovery_required` and never repairs; writable open performs recovery.
- [x] Engine close/reopen and committed object verification.

### Durability and checkpoint
- [x] Atomic publication for immutable blobs, snapshots, checkpoint slots and catalog images.
- [x] POSIX parent-directory fsync after namespace changes (Linux, macOS and FreeBSD).
- [x] Alternating CRC-protected WAL checkpoint slots anchored to sequence, digest and transaction counters.
- [x] Versioned CRC-protected catalog checkpoint image tied to the exact WAL anchor.
- [x] Incremental catalog replay applies the committed suffix after a validated image; prefix is still scanned for chain integrity.
- [x] Missing, corrupt or stale checkpoint image falls back to authoritative WAL replay.
- [x] Full integrity scan validates every segment chain, transaction digest and catalog-referenced object.
- [x] Windows directory metadata flush is explicitly excluded from the supported durability contract; the API and `verify --json` expose `directory_sync_supported=false` and `status=degraded`.
- [x] Linux process-kill tests cover WAL, multi-operation commit, checkpoint/image publication, segment footer and directory-sync boundaries. macOS/Windows run build, unit and cross-process lock coverage; process-kill evidence is not claimed for those OS.

### Concurrency and visibility
- [x] One exclusive writer lock per store.
- [x] Shared locks for multiple read-only Engine instances.
- [x] Engine.openReadOnly opens a stable committed view and rejects mutations.
- [x] Lock test verifies multiple shared readers and nonblocking writer exclusion.
- [x] POSIX cross-process exclusive-writer contention runs on Linux/macOS; Windows uses a native `LockFileEx` contention test.
- [x] Cross-process lock contention is verified in CI on Linux, macOS and Windows.
- [x] Writer waits while shared read locks are held; read-only verification uses a shared lock and never mutates the store.

### Fault testing and resource bounds
- [x] Same LogStore implementation is exercised against the deterministic in-memory backend.
- [x] Short writes, failed writes, failed sync and crash/reopen tests.
- [x] Exhaustive transaction byte-cut matrix (289 cut positions for the representative transaction).
- [x] Seeded deterministic write-cut matrix (64 reproducible seeds).
- [x] Durable bit-flip corruption matrix (32 seeds), record-reordering rejection and truncated-commit-tail recovery.
- [x] Recovery caps pending operations at 4,096 and pending transaction payload at 60 MiB.
- [x] Batch API caps operation count at 4,096 and aggregate payload at 60 MiB; each queue is synchronous and bounded.
- [x] Directory-sync fault injection through Storage Backend for atomic publication and segment create/rotation.
- [x] Seeded mixed operation schedules cover create/write/file sync/directory sync/rename/link/truncate/remove and before/after-effect outcomes; real process-kill hooks cover checkpoint and rename boundaries.
- [x] Exact-head CI run 48877414020 passes build/unit on all three OS; Linux process-kill/crash matrix; POSIX lock contention on Linux/macOS; Windows `LockFileEx` contention.
- [x] Exact-head macOS build/unit and POSIX cross-process lock tests pass.

**Phase 1 exit criteria**
- [x] No incomplete transaction is exposed as committed.
- [x] Committed state survives close/reopen and checkpoint-image fallback.
- [x] Multi-operation transaction commit is atomic at the Engine catalog publication boundary.
- [x] Multiple read-only views coexist and exclude writers through shared/exclusive store locks.
- [x] Full exact-head build/unit CI matrix passes on Linux, macOS and Windows.
- [x] Cross-process lock contention passes on all three platforms; Linux process-kill durability-boundary matrix passes.
- [x] Windows namespace durability is explicitly excluded and reported by `directory_sync_supported=false` / `status=degraded`.
- [x] Resource limits, read-only `recovery_required` behavior and writable recovery are documented and regression-tested.

## Phase 2 — Content storage (P1)

**Implementation merged — UNVERIFIED. Exit gate OPEN.**
- [x] Bounded streaming writer/import/export with finish and abort.
- [x] Incremental fixed-size and gear v1 chunker; full versioned configuration.
- [x] Strong blob/chunk/pack identifier boundaries; SHA-256 compatibility.
- [x] Immutable chunk records, ordered manifests and reconstruction.
- [x] Multi-record immutable pack writer with atomic seal and rotation (16 MiB).
- [x] Bounded batch writer and explicit single active writer.
- [x] Rebuildable content index with offset, codec and stored/logical lengths.
- [x] Optional per-chunk Zstandard using system libzstd.
- [x] WAL/catalog integration and mixed snapshot restore.
- [x] Cross-object dedup and CDC insertion reuse test.
- [x] Storage statistics and deterministic benchmark script.
- [ ] Execute build/tests including optional codec, P0 regression and P1 crash matrix.
- [ ] Measure fixed vs gear (not FastCDC), throughput and RSS.
- [ ] Review dependency pin/distribution policy; certify only after verification.

## Phase 3 — Versioned object engine (P2)

**Implementation merged — UNVERIFIED; exit gate OPEN.**
- [x] Explicit namespaces and stable logical objects.
- [x] Immutable revisions, parent links, tombstones, logical content IDs.
- [x] Full namespace and explicit-set immutable snapshots.
- [x] Indexed revision history and revision/snapshot compare.
- [x] Revision/head restore, historical export and portable bundle import/export.
- [x] Opaque bounded revision and snapshot metadata.
- [x] Transactional tags and references.
- [x] WAL staging/replay, historical blob retention roots, verify JSON metrics.
- [x] Regression tests and Linux P2 crash test script.
- [ ] Run build/unit, P0/P1 regression and P2 crash matrix; validate import failure behavior.
- [ ] Measure history/replay scaling, assess structural sharing and checkpointing.
- [ ] Review old-reader compatibility barrier and certify P1/P2 exit gates.

## Phase 4 — Maintenance and scale (P3/P4)

### P3 maintenance — implementation merged, UNVERIFIED
- [x] Shared retention roots for verification and maintenance; explicit transactional blob pins.
- [x] Read-only dry-run, exact plan token, exclusive-lock replan, fail-closed checks.
- [x] Mark-and-sweep of unrooted loose objects and manifests.
- [x] Token-gated cleanup of recognized stale atomic temporary files.
- [x] Per-pack atomic rewrite of canonical live records; sealed empty ordinals.
- [x] Explicit derived checkpoint repair, supported tail recovery, verified loose-blob repair.
- [x] Loose-to-packed migration with optional durable retirement; legacy pack sealing.
- [x] CLI JSON and regression / process-kill scripts.
- [ ] Execute build, tests, crash matrix and scale benchmarks; certify exit gate.
- [ ] Cross-pack consolidation / empty pack-file retirement (requires layout generation or equivalent safety design).
- [ ] History pruning / retention policy beyond preserve-all and explicit pins; forensic repair of damaged authoritative storage; old-reader compatibility barrier.

### P4 performance and scale (core implemented, UNVERIFIED)
- [x] Atomic multi-file ingestion, selective staging, per-transaction verification reuse.
- [x] Configurable transaction/operation checkpoint scheduling and explicit checkpoint.
- [x] Independent shared-lock readers, optional nonblocking lock.
- [x] Bounded opt-in per-reader chunk cache and strict/partial range API.
- [x] Version event-prefix sharing and optional WAL handle reuse.
- [x] Comparative benchmark and Linux process-kill script.
- [ ] Run build, tests, crash matrix, benchmark and profile resource/latency/amplification.
- [x] P2 shadow journal checkpoint codec and explicit comparison (A1; UNVERIFIED).
- [ ] Enable P2 checkpoint recovery only after verification; persistent map/structural-sharing evaluation.
- [ ] Benchmark single-file vs segmented packs and sorted/hash/LSM indexes.
- [ ] Cross-transaction group commit only after measuring existing atomic batches.

## Phase 5 — Stable developer experience (P4)
- [x] Zig SDK candidate facade, package and example.
- [x] Session CLI with JSON statistics and maintenance/version APIs.
- [x] Optional C ABI identity utilities, header and C example.
- [ ] Full store lifecycle C ABI, error and ownership contract review.
- [ ] Verify API compilation, C linking and runtime compatibility before stable release.
- [ ] Complete import/export and migration verification.

## Phase 6 — Optional integrations
- [ ] Filesystem tree adapter.
- [ ] Web archive adapter.
- [ ] Dataset/artifact adapter.
- [ ] JSON/document convenience adapter.
- [ ] Rust and Node.js bindings.
- [ ] Optional server and remote backend.

## Deferred until justified
- Multi-writer MVCC.
- Distributed replication.
- SQL query engine.
- Vector search.
- Domain-specific schemas in the core.
- Mandatory delta encoding.

## Active post-merge queue
See [NEXT_WORK.md](NEXT_WORK.md). A1 derived version checkpoint shadow candidate is implemented (UNVERIFIED); next: read-only SDK completeness, portable format validation, instrumentation, domain-neutral adapters and benchmark harnesses. Defer production activation of new formats and destructive maintenance until verification. Defer index architecture selection, group commit and concurrency redesign until measured evidence.

A1 implementation details: [NEXT_WORK.md](NEXT_WORK.md). Normal WAL recovery is unchanged. A2 is the next code-first task.

## A2–A8 follow-up scope
All code-first scopes in [NEXT_WORK.md](NEXT_WORK.md) now have implementation/harnesses (UNVERIFIED). Read SDK, preview, offline inspector, session counters, application adapters, experimental benchmark/fault scripts and stateless C helpers landed. Remaining gates: integrated build and fault matrix, real measured performance and memory, actual compatibility evidence, default checkpoint recovery, full storage ABI, cross-pack repack/pruning and concurrency redesign. Do not mark release ready.
