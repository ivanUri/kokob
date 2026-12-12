# KokoB — Architecture

**Status:** P0–P4 integrated implementation baseline; P1–P4 unverified; future components remain proposals  
**Scope:** General-purpose embedded versioned storage engine  
**Implementation baseline:** Zig 0.17.1

## 1. Product boundary

KokoB stores immutable content and manages logical identities, revisions and consistent snapshots. It does not interpret application payloads.

The core must not contain concepts such as Agent, Conversation, Crawl, Browser, Document, Dataset or Workspace as mandatory domain types. These may be represented by ordinary namespaces, keys and opaque metadata, or implemented by adapters above the public API.

KokoB is not a SQL database, vector database, search engine, crawler or backup scheduler.

## 1.1 Foundational architectural invariant

**Data is universal. Semantics belong to applications.**

KokoB is an independent, general-purpose embedded versioned storage engine. Its architecture, public contracts and roadmap must remain valid even if every reference application, including BState, is removed. No application or workload is privileged as the definition of the core.

### Separation of responsibilities

- The core owns content identity, logical object identity, revisions, snapshots, transactions, integrity, durability, recovery, indexing, deduplication, compression, retention primitives and physical storage.
- Applications own domain schemas, business state, lifecycle transitions, capture triggers, interpretation, semantic comparison, workflow and external side effects.
- Application-defined states and metadata are opaque to the core. The core may enforce generic framing, size, integrity and transactional constraints, but must not interpret domain values or enforce domain transitions.
- Storage states (committed, tombstoned, reachable, corruption diagnostics) are distinct from application states (draft, approved, training, published, checkpoint). These examples describe semantic categories, not a new persisted enum or API.
- Adapters use public contracts; core modules must not depend on adapters or application packages.

The same primitives can represent a CAD design, dataset, document, backup, browser resource, business record or workspace. Applications choose their own mapping from domain identities and states to objects, revisions, snapshots and opaque metadata. Opaque metadata references do not implicitly create retention roots or transactional guarantees.

### Core change admission rule

Before proposing a core change, document:
1. The storage-level problem and invariant it addresses.
2. Its usefulness independently of the motivating application, across representative workloads.
3. Why existing public primitives or an application-layer adapter are insufficient.
4. Evidence appropriate to the claim: source analysis, correctness tests, fault injection or reproducible benchmarks.
5. Compatibility, resource bounds, durability and recovery implications.

A reference application may reveal a limitation, but its requirements alone do not determine core architecture or roadmap priority. Application-specific behavior stays outside the core. General storage improvements remain welcome when justified independently; this invariant does not freeze implementation choices.

Prioritize correctness, durability, storage efficiency, performance, scalability, portability and developer experience using diverse workloads. Do not introduce application-specific persistent record types, mandatory metadata fields or dependencies merely to simplify one integration.

This is a normative design constraint for future ADRs, implementation reviews and roadmap decisions. It does not assert that existing implementations are verified or production-ready.

## 2. Data model

- **Store:** durable repository and consistency/recovery boundary.
- **Namespace:** optional logical partition for organization and isolation.
- **Object:** stable logical identity chosen by the application.
- **Blob:** immutable byte sequence identified by digest.
- **Revision:** immutable committed version of an object, referencing content and optional metadata.
- **Snapshot:** immutable point-in-time mapping of objects to revisions.
- **Manifest:** mapping from logical identities to immutable revision/content references.
- **Transaction:** atomic group of content references and metadata mutations.
- **Tag/reference:** mutable named pointer to a revision or snapshot.

An object may represent a file, resource, dataset partition, generated artifact or arbitrary payload. The core does not need to know which.

## 3. Identity domains

Keep these identifiers separate:

- Object ID: stable logical identity.
- Revision ID: identity of one immutable logical version.
- Content ID: digest of bytes or canonical chunk content.
- Snapshot ID: identity of a consistent collection state.
- Physical location: pack/segment and offset; internal and relocatable.

A content digest must not be the sole logical object identity. Different objects may contain identical bytes and share content while retaining separate histories.

## 4. Layered architecture

~~~text
Application / adapter / CLI / SDK
              |
          Public API
              |
        Versioned Engine
   Object | Revision | Snapshot
              |
         Content Engine
   Hash | Chunk | Dedup | Codec
              |
       Transaction Manager
     WAL | Commit | Recovery
              |
       Storage / Index Layer
    Pack | Index | Cache | Catalog
              |
       Storage Backend Interface
              |
       Filesystem backend (first)
~~~

### Dependency rules

1. Public API must not expose physical pack offsets as persistent identifiers.
2. Application adapters depend on the public API, never internal storage modules.
3. Version engine depends on abstract content and transaction interfaces.
4. Content algorithms do not depend on snapshot semantics.
5. Indexes are accelerators and must be rebuildable from committed records.
6. Filesystem backend is an implementation of a storage interface.
7. CLI is a thin client of the public API.
8. Domain-specific parsing and diff logic belongs in adapters.

## 5. Logical versus physical storage

Logical objects and revisions reference immutable content IDs. The storage layer maps content IDs to physical locations.

Proposed content path:
1. Stream input and compute digest.
2. Split large content through a pluggable chunker.
3. Deduplicate each chunk by content ID.
4. Compress chunks independently when beneficial.
5. Append new chunks to pack/segment files.
6. Record content ID to physical location in a rebuildable index.
7. Commit references and manifests transactionally.

Pack storage is a strong candidate to avoid one-file-per-chunk overhead and improve sequential I/O. Exact pack framing, footer/index layout and sealing rules remain an ADR to finalize before implementation.

## 6. Chunking and delta policy

Use a hybrid strategy:
- Whole-content hashing for identity and exact duplicate detection.
- Content-defined chunking for stable boundaries when insertions shift later bytes.
- Fixed-size chunking remains a benchmark baseline.
- Delta encoding is optional and selected only when measured savings justify CPU and restore complexity.
- Never allow unbounded delta chains.
- Reads must have a bounded reconstruction path.

Chunking parameters must be recorded in store metadata. Changing parameters must not silently reinterpret existing content.

## 7. Transaction and recovery model

Initial production target:
- Single writer per store.
- Multiple readers with explicitly defined snapshot visibility.
- Append-only transaction log or WAL.
- Transaction begin and operation records.
- Durable commit record.
- Recovery replays committed transactions and ignores incomplete transactions.
- Checksums and sequence numbers on records.
- Explicit durability mode defining when a successful commit is durable.

The ordering of pack writes, WAL sync, commit marker, manifest publication and directory sync must be specified in a transaction ADR and validated with fault injection. Do not claim ACID or power-loss durability until those tests pass.

## 8. Index and catalog

Do not begin with an LSM tree by default. Select the first index based on measured cardinality, lookup patterns, write amplification and recovery requirements.

Requirements:
- Content ID lookup to physical location.
- Object ID lookup to latest revision.
- Revision and snapshot enumeration.
- Rebuild from authoritative committed records.
- Checksums and generation/version metadata.
- Safe replacement after rebuild.

A sorted or hash-based index may be sufficient initially. RocksDB-style LSM, B+Tree or other structures are options, not commitments.

## 9. Snapshot semantics

A snapshot is a consistent immutable mapping from object identities to revision IDs, scoped to a namespace or explicit collection.

Snapshot creation must capture a consistent transaction-visible state, store references to immutable revisions, avoid copying payload bytes, carry metadata and format version, be independently verifiable, and support retention/deletion through safe GC.

A snapshot is not merely a copy of a mutable working manifest.

## 10. Streaming and memory

Large objects must not require full buffering in RAM. Public APIs should support reader-based ingest, streaming retrieval, bounded buffers, cancellation and I/O errors, incremental hashing and configurable chunking. Byte-slice helpers are convenience methods for small values.

## 11. Garbage collection and compaction

GC is a reachability problem:
1. Determine roots: retained snapshots, explicit references/tags and live object heads according to retention policy.
2. Traverse revision and manifest references.
3. Mark reachable content IDs.
4. Build a safe relocation/compaction plan.
5. Copy live records to new packs.
6. Atomically publish a new index/catalog generation.
7. Reclaim old packs only after no reader can reference them.

Never delete content solely because an index entry is absent. GC must be transaction-aware and crash-safe.

## 12. Proposed source boundaries

~~~text
src/
  main.zig
  api/
  engine/
  core/
    digest/
    chunker/
    codec/
  transaction/
  storage/
    backend/
    filesystem/
    pack/
    index/
    cache/
  maintenance/
  adapters/
~~~

Do not create empty modules to match this tree. Introduce modules when behavior is implemented and tested.

## 13. Initial concurrency contract

- One writer lock per store.
- Multiple readers may read committed immutable content.
- Readers observe a consistent committed catalog generation.
- No reader sees partially committed revisions or snapshots.
- Cross-process locking semantics must be documented and tested.
- MVCC and multiple concurrent writers are deferred.

## 14. Format compatibility

Every persistent record family needs record type, format version, length framing, checksum, explicit byte order, bounded lengths and validation. Store metadata records format and feature versions. Incompatible changes require migration or an explicit refusal to open; never silently reinterpret bytes.

## 15. Decisions requiring ADRs

| ADR | Decision |
|---|---|
| 001 | Binary record and pack format |
| 002 | WAL/commit ordering and durability modes |
| 003 | Chunker interface and default parameters |
| 004 | Index structure and rebuild strategy |
| 005 | Snapshot catalog and ID allocation |
| 006 | Reader visibility and cross-process locking |
| 007 | GC roots, retention and safe reclamation |
| 008 | Compression and codec framing |
| 009 | Metadata encoding and limits |
| 010 | Store format migration policy |

## 16. Current implementation gap

The current prototype uses whole-payload files, a line-oriented mutable manifest and direct writes. It does not implement transaction, pack, chunk, index, snapshot-consistency or recovery guarantees described above.

This is a target design. Implementation status must be tracked separately and marked complete only after tests demonstrate the behavior.


## 17. Engineering lessons adopted from TigerBeetle

TigerBeetle is a distributed financial database, not a direct storage-engine blueprint for KokoB. The following principles are adapted only where they fit KokoB's general-purpose, variable-sized content workload.

### 17.1 Deterministic storage state transitions

- Recovery must replay the same committed record sequence into the same logical catalog.
- Record ordering, ID allocation, manifest encoding and conflict resolution must be deterministic.
- Avoid timestamps, random values or filesystem enumeration order as hidden inputs to recovery.
- Randomized tests must accept and report a reproducible seed.
- Byte-for-byte physical determinism is a later optimization, not a requirement for the first local store.

### 17.2 Append-only authority, derived catalog

The durable transaction/record log is the authority for committed mutations. In-memory catalog state and lookup indexes are derived and rebuildable.

A checkpoint may summarize a committed prefix. Recovery loads the latest valid checkpoint and replays the committed suffix. Checkpoint publication must be atomic and must never advance beyond durable committed records.

### 17.3 Hash-chain records and externally anchored checksums

Each record carries a checksum for accidental corruption detection. The next record or segment footer should bind the previous record/segment digest, sequence and format identity. Segment metadata/checksums should be stored outside the payload they validate where practical, so a misdirected read is detectable.

Use a modern cryptographic digest for content identity and chain integrity where adversarial collision resistance matters. CRC is suitable only for fast accidental-corruption checks, not content identity or authentication.

### 17.4 Bounded blocks, streaming payloads

Adopt a fixed-size physical block layer for pack/index metadata and bounded I/O buffers. Do not force arbitrary user payloads into fixed-size records: large content remains streamed and is represented by chunk descriptors. Block size and chunk size are separate tunable concepts and must be benchmarked.

A single-file data container is a candidate, not a commitment. Compare it with segmented pack files on portability, append behavior, recovery, compaction and operational simplicity before freezing the format.

### 17.5 Batching and control/data plane separation

Batch record appends, index updates and sync operations where durability semantics permit. Keep transaction validation, allocation and scheduling outside the hot per-record copy/hash/write loops. A batch must have explicit maximum bytes, record count and latency policy; it must not create unbounded buffering.

### 17.6 Sequential commit, concurrent I/O

Start with one serialized commit coordinator to make ordering and atomic visibility easy to reason about. Allow bounded asynchronous reads/writes, hashing and prefetch around that coordinator. Do not equate a single-writer contract with a requirement that all disk I/O be synchronous or serial.

The first implementation may use portable Zig I/O. Platform-specific asynchronous backends are introduced only after the storage contract and benchmarks justify them.

### 17.7 Explicit resource budgets

Every queue, batch, cache, open segment, in-flight I/O, chunk buffer and recovery replay window needs a documented bound and observable high-water mark. Apply backpressure when limits are reached. Static allocation is not copied wholesale: KokoB handles arbitrary-size payloads and should use bounded streaming buffers plus allocator-backed metadata where appropriate.

### 17.8 Deterministic fault simulation

Build a storage-backend test seam that can inject short writes, failed writes, failed syncs, torn records, reordered completion, truncated segments, bit flips and process interruption at every durability boundary. Reopen the store and assert invariants after each injected failure.

A small deterministic single-process simulator is a higher priority than attempting distributed replication. It should run the actual transaction/recovery implementation against a controllable fake storage backend.

### 17.9 Do not copy blindly

- No VSR consensus, replica quorum or six-node cluster in the initial KokoB scope.
- No financial fixed-record state machine.
- No assumption that every payload fits RAM or has a fixed size.
- No LSM forest until query/index workloads prove it is needed.
- No blanket ban on dependencies or dynamic allocation.
- No hard-coded 512 KiB block size copied without measurement.

### 17.10 Revised implementation sequence

1. Specify record framing, segment lifecycle and durability boundaries.
2. Implement bounded append/read primitives and checksum/hash-chain validation.
3. Implement transaction commit and crash recovery over a deterministic storage interface.
4. Add atomic checkpoints and replay.
5. Add fault simulation before adding chunking or compaction.
6. Add streaming chunk/pack storage and rebuildable indexes.
7. Benchmark index alternatives; consider LSM only when workloads justify it.


## 18. Implemented local WAL integration (December 2026)

The current implementation adds a filesystem-backed multi-segment WAL and routes the public Engine mutation path through committed operations.

- Segment sequence and SHA-256 chaining continue across segment footers; a transaction is kept within one segment by reserving its encoded footprint before Begin.
- The filesystem backend holds a store-wide exclusive writer lock. The in-memory fault backend implements the same backend contract and is used to test the LogStore itself.
- Recovery validates every segment in order, truncates a torn final frame, and removes a trailing transaction without Commit before new writes are accepted.
- Engine writes immutable blob bytes and syncs the blob before committing the catalog mutation. The in-memory catalog changes only after the WAL Commit has synced.
- Snapshot creation is recorded in the WAL; recovery recreates its manifest file when needed. Restore is a committed state replacement.
- Legacy \`working.manifest\` is read only for one-time migration when no committed WAL transaction exists.

### Checkpoint semantics in this implementation

Checkpoint slots currently store a versioned, CRC-protected anchor: generation, committed sequence, transaction/operation counts and the record digest. Startup validates that anchor against the actual WAL. A bad or stale checkpoint is ignored and full replay is performed.

This is intentionally not yet a checkpoint fast-recovery implementation: no materialized catalog image is persisted, so startup does not skip the prefix. The next step is to atomically persist the catalog image with the checkpoint, verify the exact log anchor, then replay only the committed suffix.

### Durability boundary

Blob contents are synced before their references can commit. WAL Commit and checkpoint files are synced before success is returned. The filesystem backend also holds a writer lock for the lifetime of the store.

Directory-entry durability and power-loss guarantees still require platform-specific directory sync and process-kill testing. Do not describe the current implementation as proven power-loss safe on every filesystem.


## 19. P0.3 durability implementation

### Publication order
1. Immutable blob bytes are written to an unnamed atomic file, synced, then atomically linked into the content-addressed path.
2. The containing directory is fsynced on POSIX before a WAL transaction can reference the object.
3. WAL operation and Commit frames are appended; Commit is synced before Engine catalog state is published.
4. Checkpoint anchor is written using atomic replacement and synced.
5. The matching catalog image is encoded with generation, WAL anchor, transaction/operation counts, state length and CRC32; it is synced and atomically replaced.
6. Parent directories are fsynced after POSIX create/rename/link operations.

### Recovery
- Startup validates the checkpoint anchor against the WAL.
- A catalog image is trusted only if generation, last sequence, transaction count, operation count and SHA-256 anchor match the validated checkpoint.
- If valid, Engine restores the catalog image and applies only committed transactions after the anchor.
- If missing, corrupt or stale, Engine performs full WAL replay.
- Both paths scan segment frames to validate global sequence and hash-chain continuity. Incremental replay currently saves transaction decoding/catalog application work, not all prefix reads.

### Platform contract
- Directory fsync is implemented through POSIX libc for Linux, macOS and FreeBSD.
- Windows currently reports directory-sync unsupported internally; callers preserve functionality but cannot claim directory-entry power-loss durability.
- CI must be green before the P0.3 branch is merged. Linux process-kill testing is included; boundary-specific crash testing remains incomplete.


## 19. Reliable local store concurrency and transaction contract

### Multi-operation transactions
- A batch reserves the complete encoded footprint before Begin: Begin frame, each Operation frame and transaction ID, Commit frame, and footer reserve.
- Operation count and aggregate payload bytes are bounded before the first WAL byte is written.
- Commit is rejected unless exactly the reserved number of operations and payload bytes have been appended.
- Engine mutation APIs stage the resulting catalog separately, write and sync the WAL Commit, then publish the catalog with one pointer swap.
- Snapshot files are derived materializations. If their publication fails after Commit, the Engine is poisoned and must be reopened; WAL replay repairs the materialization.

### Reader/writer isolation
- Exactly one exclusive writer lock is held for the lifetime of a writable Engine.
- Read-only Engine instances hold shared locks; several readers may coexist.
- An exclusive writer cannot open while any shared reader is active. Readers observe the committed state loaded at open and do not follow later commits.
- Read-only recovery never truncates or repairs storage. If the store needs recovery, open it writable first so recovery can repair the tail.
- Multi-writer MVCC and concurrent read/write operation are intentionally deferred.

### Resource bounds
- At most 4,096 operations per transaction.
- Aggregate transaction payload is bounded to 60 MiB, subject to the selected segment size and framing overhead.
- Recovery buffers at most 4,096 pending operations and 60 MiB of pending payload for a transaction.
- Segment scan is bounded by the 64 MiB segment limit.
- Whole-buffer get is limited to 1 GiB; streaming APIs avoid full-blob allocation.

### Durability platform contract
- POSIX parent-directory fsync is implemented on Linux, macOS and FreeBSD.
- Windows directory metadata flush is not implemented; file sync does not imply durable directory-entry publication.
- Process-kill testing currently covers Linux object ingestion. WAL byte-cut/corruption cases use the same LogStore implementation against MemoryFault.


### Storage backend durability seam
- The backend contract includes file sync, atomic publication, directory sync and parent-directory sync.
- FileSystem delegates directory sync to the platform durability layer.
- MemoryFault injects directory-sync failure through the same backend calls used by LogStore atomic publication and segment creation/rotation.
- A failed namespace sync is a failed publication. Callers must not advance the committed state or continue using a poisoned writer.


### P1 content path (implemented, verification pending)
`input → bounded chunker → staged unique records → sealed pack(s) → ordered manifest → WAL → catalog`
- Packed put is opt-in; legacy loose put unchanged. Shared logical SHA-256 supports mixed snapshots.
- 4 MiB chunk, 16 MiB pack, 65,536 manifest entries, 1 GiB blob, 1,048,576 unique index entries.
- Seal validates body; derived index rebuilt from records; positional reads allocate bounded records, not whole packs. Export publishes after full digest verification.
- One active pack batch. Uncertain pack publication poisons writer until reopen. Abort may leave sealed orphan packs, never commits reference.
- Verify rebuilds index read-only; separates referenced and physical storage. Corrupt pack fails closed. No deletion, compaction or persisted index checkpoint.
- Optional system Zstd; raw default. New readers accept v1; older readers cannot interpret new formats.


### P2 versioned object path (implemented, unverified)
`logical object → immutable revision → BlobId → loose/packed storage`
- Version event operations (WAL 4 and 5) use the existing transaction protocol and staged in-memory projection. WAL remains the only metadata authority.
- P2 replay is independent of legacy catalog checkpoint; full replay on open, compare rebuilt projection and journal during verify. Legacy catalog APIs unchanged.
- Object ID is namespaced stable identity; parent chain is chronological. Visible head can move on snapshot restore, last revision persists. Tombstones retain history.
- Full snapshots capture sorted live head references; selected snapshots restore only explicit items. Tags are mutable references to immutable targets.
- Bounds: 32 MiB event journal, 65,536 events, 65,536 snapshot items, 64 KiB opaque metadata. Stage copies full event projection on version mutations; immutable blobs are shared. No new B-tree/MVCC/metadata database.
- Bundle exports canonical journal and logical blob bytes; import validates before one WAL commit. Older binaries unsupported with P2 WAL. No automatic GC or history pruning.


### P3 maintenance path (implemented, unverified)
`verified WAL + catalog + revisions + pins → mark → deterministic dry-run plan → exclusive replan → apply → verify`
- Root enumeration is shared with integrity verifier; every P2 non-tombstone revision is retained. Explicit pins are version journal events (kinds 7/8) in existing WAL op 4.
- GC sweeps only canonical unrooted loose objects and manifests. Cleanup is separate and token-gated. Each unlink syncs parent. Compaction marks every surviving manifest (including unswept orphan manifests) and syncs manifest namespace before freeing chunks.
- Compaction rewrites the same ordinal atomically, retaining canonical live records, removing dead/duplicate bytes, and preserving empty sealed pack files. Rebuild index after offset changes. No cross-pack consolidation; old pack envelope v1 readers may reject empty seals.
- Repair regenerates derived checkpoints from verified WAL and can restore a loose object from a digest-matching source. Authoritative corruption is not silently repaired. Migration copies loose data to packed representation and optionally retires loose only after verification/sync.
- Maintenance destructive apply requires directory-sync support, exclusive Engine lock, no live batch or transaction, and clean integrity preflight. No auto-GC or history pruning. All tests pending.


### P4 performance and SDK (core implemented, unverified)
- Engine options select checkpoint thresholds, nonblocking lock, read cache and WAL handle reuse. Default behavior is unchanged. WAL remains synced on every successful commit; checkpoint work is derived and schedulable.
- Selective transaction staging and per-transaction digest validation reuse; P2 stage shares immutable event prefix and copies maps. Durable commit precedes allocation-free ownership adoption. Combined replay without a checkpoint avoids a redundant pass.
- Atomic batch file ingestion publishes content before committing all references. Failure may leave orphan bytes. WAL handle reuse is scoped to transaction/rotation and closes on sync.
- Independent reader sessions share the store lock; no concurrent access to one handle, no writer/reader overlap. Per-reader LRU bounded to 64 MiB payload and 256 entries, disabled by default; verify bypasses cache. Strict range authenticates full blob, touched-chunk mode is explicitly weaker for packed content.
- Public Zig package facade with explicit allocator/Io and ownership. C ABI identity helpers only. No new disk format. Remaining work: P2 derived checkpoint, deeper persistent structures/group commit, full C store ABI, performance measurements and platform verification.

### Post-merge architecture boundary
Integrated source baseline `721e915f292239c613f94d1a97407a1e20f8b227`. No new format or durability guarantees from merging. Derived P2 checkpoint work should first land as bounded codec and shadow validation, with WAL remaining authoritative and default recovery unchanged until fault testing. New adapters must use the public SDK and not introduce domain-specific storage into core. See [NEXT_WORK.md](NEXT_WORK.md).

### A1 derived version checkpoint shadow
KOVC v1 is a bounded sidecar containing an exact selected legacy checkpoint anchor and canonical KOVJ journal, authenticated by SHA-256. Explicit publication follows verified WAL, legacy checkpoint, file sync, atomic replace and directory sync. Shadow reconstructs prefix independently before suffix replay and compares final projection; live recovery remains full WAL. Normal checkpoint never writes it. Not a persistent map or measured performance optimization. See NEXT_WORK.md. Implemented, unverified.

### A2–A8 API and diagnostic boundary
Read queries return owned metadata or value rows; scoped cursors invalidate on any version journal change. Restore preview is a projection comparison only. Format inspector is offline and bounded, not authoritative verification. Runtime counters report logical/physical publication and backend method work, not physical device writes. Application manifest is opaque data, no implicit retention. Prototype benchmarks stay outside production path; C ABI v1 advertises identity helpers only. See NEXT_WORK.md and C_ABI_CONTRACT.md.
