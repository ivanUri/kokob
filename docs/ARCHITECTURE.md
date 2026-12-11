# KokoB — Architecture

**Status:** Proposed architecture baseline  
**Scope:** General-purpose embedded versioned storage engine  
**Implementation baseline:** Zig 0.15.2

## 1. Product boundary

KokoB stores immutable content and manages logical identities, revisions and consistent snapshots. It does not interpret application payloads.

The core must not contain concepts such as Agent, Conversation, Crawl, Browser, Document, Dataset or Workspace as mandatory domain types. These may be represented by ordinary namespaces, keys and opaque metadata, or implemented by adapters above the public API.

KokoB is not a SQL database, vector database, search engine, crawler or backup scheduler.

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
