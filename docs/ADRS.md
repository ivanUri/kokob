# KokoB Architecture Decision Records

## ADR-000 — General-purpose, domain-neutral core

**Status:** Accepted

### Context
KokoB may be used by crawlers, build systems, data pipelines, applications, backup tools, research platforms, AI systems and future workloads. Defining the product around one customer or framework would constrain the storage model.

### Decision
KokoB is a general-purpose embedded versioned storage engine. The core understands stores, namespaces, objects, blobs, revisions, snapshots, transactions and references. Application-specific semantics are implemented by adapters above the public API.

### Consequences
- No mandatory Agent, Browser, Crawl, Conversation, Document, Dataset or Workspace types in the core.
- Payloads are binary-agnostic.
- Metadata is opaque to the core except for bounded system fields.
- Use cases are demonstrated through adapters and examples.
- API supports simple blob storage and versioned logical objects.

## ADR-001 — Embedded-first deployment

**Status:** Accepted

The engine is a library first. CLI and optional server are clients/adapters over the same public API. No network protocol belongs in the storage core.

## ADR-002 — Immutable content and revisions

**Status:** Accepted

Stored blobs and committed revisions are immutable. Updates create new content and revisions; mutable tags or heads point to immutable versions. Snapshots store references rather than payload copies. GC operates on reachability from retained roots.

## ADR-003 — Separate logical identity, content identity and physical location

**Status:** Accepted

Object ID, Revision ID, Content ID and physical location are separate concepts. Compaction may move bytes without changing public identities. Different objects with identical bytes retain separate histories while sharing content.

## ADR-004 — Streaming is foundational

**Status:** Accepted

Large content is ingested and retrieved through reader/writer interfaces with bounded memory. Byte-slice helpers are convenience APIs. Hashing and chunking are incremental.

## ADR-005 — Single writer before multi-writer

**Status:** Proposed baseline

Initial reliability target is one writer per store and multiple readers of committed state. MVCC and multiple concurrent writers are deferred. Cross-process locking and reader visibility still require specification and tests.

## ADR-006 — Hybrid content storage

**Status:** Proposed

Combine exact content deduplication, chunk-level sharing and optional compression. Delta encoding is not mandatory and must have bounded restore cost. FastCDC and fixed-size chunking must be benchmarked.

## ADR-007 — Indexes are rebuildable accelerators

**Status:** Proposed

Committed storage records and manifests are authoritative. Indexes can be rebuilt and must not be the only copy of essential data. The first index structure is selected from workload measurements.

## Open decisions

- Pack record format and sealing protocol.
- WAL ordering, sync semantics and durability modes.
- Default chunking parameters.
- Index implementation.
- Snapshot catalog representation.
- Metadata encoding and limits.
- GC retention roots and compaction protocol.
- Format migration strategy.


## ADR-008 — Deterministic recovery and authoritative append log

**Status:** Accepted

### Context
A mutable manifest alone is difficult to recover safely after interruption. TigerBeetle demonstrates the value of an append-only authoritative log, deterministic state transitions and rebuilding derived state.

### Decision
KokoB's committed transaction records are the authority. Catalogs and indexes are derived state. Recovery starts from a validated checkpoint and replays the committed log suffix in sequence order. Given the same valid store bytes and format version, recovery must produce the same logical state.

### Consequences
- No hidden dependence on wall-clock time, random allocation or filesystem enumeration order.
- Sequence allocation and conflict rules are explicit.
- Checkpoints never advance beyond durable committed records.
- Reproducible seeds are required for randomized recovery tests.
- Physical byte-for-byte determinism is not required in the first local implementation.

## ADR-009 — Hash-chained record and segment integrity

**Status:** Accepted for design; implementation pending

### Decision
Records have bounded length framing, explicit format version, sequence and checksum. Segment footers bind segment identity, sequence range and digest of the previous segment. Where practical, checksums for a data block are anchored in parent/index metadata rather than only inside the block itself.

CRC is for accidental corruption detection. Cryptographic digests are used for content identity and hash-chain integrity. Neither is presented as authentication without a keyed construction.

### Consequences
- Detect truncated, reordered, duplicated and misdirected records.
- Support full verification and future repair tooling.
- The existing record header codec is a prototype and does not yet implement a persistent hash-chained segment format.

## ADR-010 — Bounded batching and resource budgets

**Status:** Accepted

### Decision
Every queue, batch, cache, buffer pool and in-flight I/O class has explicit limits. Batch writes and sync operations to amortize overhead, while bounding bytes, record count and maximum wait time. When a limit is reached, apply backpressure rather than allowing unbounded memory growth.

### Consequences
- Streaming buffers remain bounded regardless of payload size.
- Batch sizing is benchmark-driven and configurable within safe limits.
- Expose high-water marks and backpressure metrics.
- Do not copy TigerBeetle's exact batch sizes or static-allocation policy.

## ADR-011 — Serialized commit coordinator with concurrent I/O

**Status:** Accepted for initial implementation

### Decision
Use one serialized commit coordinator per store to establish transaction order and visibility. Permit bounded asynchronous I/O, hashing and prefetch around it where safe. The initial backend remains portable; platform-specific I/O engines require benchmark evidence.

### Consequences
- Simple single-writer semantics and deterministic commit order.
- I/O need not be serialized with logical commit.
- Multiple concurrent writers, MVCC and distributed consensus remain deferred.

## ADR-012 — Deterministic fault simulation before advanced optimization

**Status:** Accepted

### Decision
Build a controllable storage backend for tests and run the actual record, transaction and recovery code against injected short writes, sync failures, torn records, truncation, corruption and interruption at durability boundaries. Every randomized failure run reports a reproducible seed.

### Consequences
- Crash consistency is tested as behavior, not inferred from code review.
- The simulator is single-process and does not imply a distributed replication roadmap.
- Fault simulation is a Phase 1 exit requirement.


## ADR-013 — Append-only segment framing and sealing

**Status:** Accepted; initial implementation in progress

- Segment records use versioned headers, bounded payloads, CRC32 and previous-record SHA-256 digest.
- Footer binds first/last sequence, record count and digest of the preceding record.
- Sealing syncs the footer before reporting success.
- Initial segment cap is 64 MiB. Global sequence and cross-segment chaining remain open.
- CRC32 detects accidental corruption, not authentication.

## ADR-014 — Transaction commit visibility

**Status:** Accepted; initial implementation in progress

- Transaction protocol is Begin → Operation* → Commit.
- Transaction ID is 16 bytes.
- Commit records operation count and SHA-256 digest over operation payloads in order.
- Commit is synced before the transaction builder reports success.
- Recovery applies operations only after validating commit.
- Public Engine integration and cross-segment behavior remain incomplete.

## ADR-015 — Checkpoint slots

**Status:** Accepted; initial implementation in progress

- Checkpoints use a fixed versioned encoding with CRC32.
- Two slots alternate by generation; recovery chooses the highest valid slot.
- A torn inactive slot must not invalidate the other slot.
- Checkpoint/log-prefix matching and replay-suffix integration are required before using checkpoints to accelerate recovery.

## ADR-016 — Fault simulation

**Status:** Accepted; initial implementation in progress

- Model volatile versus durable bytes.
- Inject bounded short writes, write failures and sync failures.
- Simulated process death discards unsynced bytes.
- Current simulator is not yet the backend used by production Segment Writer; that seam remains P0 work.
