# KokoB Roadmap

The roadmap is use-case neutral. It prioritizes correctness and a stable general-purpose storage contract before application integrations.

## Phase 0 — Design baseline
- [x] General-purpose, domain-neutral product definition.
- [x] Separate logical object, revision, content and physical identities.
- [x] Define Store, Namespace, Object, Blob, Revision, Snapshot, Tag and Transaction.
- [x] Define layered architecture and module boundaries.
- [ ] Finalize key encoding, metadata representation and deletion semantics.
- [ ] Finalize binary format and durability decisions.

## Phase 1 — Reliable local store

The phase is not considered complete until the exit criteria at the end of this section pass on the supported platform matrix.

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
- [x] Read-only recovery rejects torn or incomplete tails rather than repairing them.
- [x] Engine close/reopen and committed object verification.

### Durability and checkpoint
- [x] Atomic publication for immutable blobs, snapshots, checkpoint slots and catalog images.
- [x] POSIX parent-directory fsync after namespace changes (Linux, macOS and FreeBSD).
- [x] Alternating CRC-protected WAL checkpoint slots anchored to sequence, digest and transaction counters.
- [x] Versioned CRC-protected catalog checkpoint image tied to the exact WAL anchor.
- [x] Incremental catalog replay applies the committed suffix after a validated image; prefix is still scanned for chain integrity.
- [x] Missing, corrupt or stale checkpoint image falls back to authoritative WAL replay.
- [x] Full integrity scan validates every segment chain, transaction digest and catalog-referenced object.
- [ ] Windows directory metadata flush. Windows currently reports this capability as unsupported; file sync alone is not a claim of full namespace durability.
- [ ] Process-kill tests at WAL write, Commit sync, checkpoint publication and directory-sync boundaries. Current real-process kill test covers interrupted object ingestion; deterministic byte-cut tests cover WAL append boundaries.

### Concurrency and visibility
- [x] One exclusive writer lock per store.
- [x] Shared locks for multiple read-only Engine instances.
- [x] Engine.openReadOnly opens a stable committed view and rejects mutations.
- [x] Lock test verifies multiple shared readers and nonblocking writer exclusion.
- [x] Linux cross-process exclusive-writer contention integration script added to CI.
- [ ] Verify cross-process lock test in CI and add equivalent coverage where supported on macOS/Windows.
- [ ] Documented behavior for writer waiting while readers hold shared locks.

### Fault testing and resource bounds
- [x] Same LogStore implementation is exercised against the deterministic in-memory backend.
- [x] Short writes, failed writes, failed sync and crash/reopen tests.
- [x] Exhaustive transaction byte-cut matrix (289 cut positions for the representative transaction).
- [x] Seeded deterministic write-cut matrix (64 reproducible seeds).
- [x] Durable bit-flip corruption matrix (32 seeds), record-reordering rejection and truncated-commit-tail recovery.
- [x] Recovery caps pending operations at 4,096 and pending transaction payload at 60 MiB.
- [x] Batch API caps operation count at 4,096 and aggregate payload at 60 MiB; each queue is synchronous and bounded.
- [x] Directory-sync fault injection through Storage Backend for atomic publication and segment create/rotation.
- [ ] Extend seeded mixed schedules to cover sync failures and every checkpoint/rename boundary.
- [x] Latest Linux build/unit/lock/process-kill jobs pass; Windows build/unit jobs pass.
- [ ] Latest macOS matrix job is queued; wait for green result.

**Phase 1 exit criteria**
- [x] No incomplete transaction is exposed as committed.
- [x] Committed state survives close/reopen and checkpoint-image fallback.
- [x] Multi-operation transaction commit is atomic at the Engine catalog publication boundary.
- [x] Multiple read-only views coexist and exclude writers through shared/exclusive store locks.
- [ ] Full CI matrix passes on Linux, macOS and Windows.
- [ ] Cross-process lock contention and process-kill durability-boundary tests pass.
- [ ] Windows namespace durability is implemented, or the supported durability contract explicitly excludes it and the API/CLI reports the limitation.
- [ ] Resource limits and recovery failure behavior are documented and regression-tested.

## Phase 2 — Content storage
- [ ] Streaming reader/writer API.
- [ ] Chunker interface.
- [ ] Benchmark fixed-size and FastCDC.
- [ ] Content-addressed chunk storage.
- [ ] Append-only pack writer/reader with segment sealing and hash-chain.
- [ ] Bounded batch writer and explicit backpressure.
- [ ] Rebuildable content index.
- [ ] Per-chunk Zstandard compression.
- [ ] Cross-object and cross-revision deduplication.
- [ ] Storage statistics.

## Phase 3 — Versioned object engine
- [ ] Namespaces and logical objects.
- [ ] Immutable revisions and manifests.
- [ ] Namespace and explicit-set snapshots.
- [ ] History and version diff.
- [ ] Restore and export.
- [ ] Opaque metadata.
- [ ] Tags and references.

## Phase 4 — Maintenance and scale
- [ ] Safe mark-and-sweep garbage collection.
- [ ] Pack compaction.
- [ ] Cache and index optimization.
- [ ] Read concurrency.
- [ ] Benchmark suite and regression tracking.
- [ ] Benchmark single-file container versus segmented packs.
- [ ] Benchmark sorted index, hash index and LSM alternatives before choosing.
- [ ] Format verification and repair tooling.

## Phase 5 — Stable developer experience
- [ ] Stable Zig API.
- [ ] CLI and machine-readable output.
- [ ] C ABI.
- [ ] Documentation and examples.
- [ ] Import/export and format migration support.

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
