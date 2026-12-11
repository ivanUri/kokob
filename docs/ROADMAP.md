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
- [x] Versioned binary record framing codec v2 (64-byte header, CRC32, SHA-256 chain).
- [x] Append-only segment writer and sequential scanner (single segment; 64 MiB cap).
- [x] Segment footer and sealing with sequence range and final digest.
- [x] Transaction Begin / Operation / Commit protocol with count and digest.
- [x] Recovery validates and applies only committed transactions (single-segment callback API).
- [x] Versioned checksummed checkpoint encoding with alternating slots.
- [x] Initial fault simulator for short writes, sync failure and torn tails.
- [ ] Replace prototype text manifest with transactionally published catalog.
- [ ] Integrate durable transaction/recovery/checkpoint into public Engine and CLI.
- [ ] Atomic publication of committed metadata.
- [ ] Recovery after process interruption across multiple segments and Engine reopen.
- [ ] Single-writer cross-process locking.
- [ ] Multiple-reader committed-state semantics.
- [ ] Deterministic storage-backend simulator with reproducible fault seeds.
- [ ] Fault injection at every write/sync/commit/checkpoint boundary.
- [ ] Full integrity verification.
- [ ] Resource budgets for buffers, queues, batches and in-flight I/O.
- [ ] Recovery from latest valid checkpoint plus committed log suffix.

**Exit:** interrupted operations recover deterministically; no incomplete transaction is exposed as committed.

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
