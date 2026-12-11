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
