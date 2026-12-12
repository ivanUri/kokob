# KokoB Data Model

**Status:** P0–P4 merged; P2/P3 model implemented (UNVERIFIED); remaining conceptual entities are proposed  
**Purpose:** Define general-purpose concepts without binding KokoB to one application domain.

## 1. Design rule

The engine stores bytes, identities and relationships between immutable versions. Applications define the meaning of those bytes.

The core must not require an AI agent, browser, crawler, file, document, dataset or backup concept.

## 2. Entities

### Store
The repository and durability boundary. It records a store UUID, format version, enabled feature profiles and creation metadata.

### Namespace
An optional logical partition for organization, isolation, retention and enumeration. Namespaces are not separate physical databases by default.

### Object
A stable logical identity inside a namespace. It has an object ID, caller-provided key, optional opaque metadata and a latest committed revision reference. Two objects may contain identical bytes and still retain distinct histories.

### Blob
An immutable byte sequence identified by content ID. It may be stored as a single payload or represented by a chunk manifest. MIME type and schema hints are optional caller metadata, not core semantics.

### Revision
An immutable version of an object. It references a blob or structured content manifest, optional parent revision, opaque metadata and commit sequence/time. Reading a revision must not require replaying all ancestors.

### Snapshot
An immutable point-in-time view of a namespace or selected object set. It records a manifest root, scope, optional parent snapshot, metadata and commit sequence/time.

### Tag / Reference
A mutable named pointer to an immutable revision or snapshot. Moving a tag is a transactional pointer update, not mutation of the target.

### Transaction
An atomic publication unit containing content references and metadata mutations. It either becomes committed and visible as a whole or is treated as incomplete during recovery.

## 3. Identity separation

| Identifier | Identifies | Immutable? |
|---|---|---|
| Store ID | Store instance | Yes |
| Namespace ID | Logical partition | Yes |
| Object ID | Logical entity | Yes |
| Revision ID | One version | Yes |
| Content ID | Byte content | Yes |
| Snapshot ID | Point-in-time view | Yes |
| Tag name | Mutable pointer | No |
| Physical location | Storage position | No |

Physical locations are never public stable identifiers. Compaction can move content without changing content IDs, object IDs or revision IDs.

## 4. Relationships

~~~text
Store
  |
  +-- Namespace
        |
        +-- Object
        |     |
        |     +-- Revision -----> Blob / Chunk Manifest
        |     +-- Revision -----> Blob / Chunk Manifest
        |
        +-- Snapshot -----------> immutable object-to-revision manifest
        |
        +-- Tag ----------------> Revision or Snapshot
~~~

Multiple revisions and objects may reference the same content. Multiple snapshots may reference the same revisions.

## 5. Snapshot scope

Two conceptual forms:
1. Namespace snapshot: captures all visible object heads in a namespace at one committed sequence.
2. Explicit-set snapshot: captures a caller-provided set of object/revision references.

A directory tree is not a mandatory core entity. A filesystem adapter can encode paths as object keys and directories as a tree manifest. A dataset adapter can encode partitions similarly.

## 6. Metadata

Core metadata is limited to identity, integrity, indexing and recovery fields.

Application metadata should be opaque, bounded, versioned bytes. SDKs may offer convenience encodings such as JSON, but the storage core must not depend on a JSON schema or parse domain fields.

Metadata size limits, indexing and encryption require separate decisions.

## 7. Content representation

A blob can be represented as a single immutable payload for small content or an ordered chunk manifest for large content. Chunk records are independently content-addressed. Compression is per chunk. Delta encoding is optional and must have bounded reconstruction cost.

## 8. Operations

Core operations:
- create/open store;
- create/list namespace;
- put/read blob;
- create/read object;
- create revision;
- list object revisions;
- diff revisions;
- create/list/restore snapshot;
- create/move/delete tag;
- verify;
- export/import;
- begin/commit/rollback transaction.

Large ingest/read operations must support streaming.

## 9. Semantics to specify before implementation

- Key encoding and normalization.
- Object deletion and tombstones.
- Revision parent semantics.
- Snapshot consistency boundary.
- Tag update semantics.
- Metadata encoding and limits.
- Transaction visibility.
- Retention and GC roots.
- Cross-namespace references.
- Import/export identity preservation.


## 10. Implemented P2 contract
- Namespaces, objects and snapshot names use case-sensitive portable safe names. Namespace and object IDs are deterministic, store-scoped domain-separated SHA-256 truncated to 128 bits, collision checked; object keys cannot be renamed in this phase.
- Revisions hold immutable parent, optional BlobId, opaque metadata and canonical event ordinal; wall-clock timestamp is deferred. No blob denotes tombstone. History follows the chronological last revision, separate from current head.
- Snapshot is immutable full namespace or selected object/revision set; no parent snapshot field yet. Full restore clears unlisted heads; selected restore overlays listed heads. Restoring a revision appends a new immutable revision.
- Tags can move or be deleted without changing immutable targets, constrained to their namespace.
- Metadata max 64 KiB per revision/snapshot; no indexing/schema/encryption. No standalone mutable object metadata.
- All immutable non-tombstone revision blobs are retention roots; tags and snapshots reference revisions in the same graph. Legacy retention policy is separate.
- Portable bundle preserves IDs by replaying canonical version events, copying logical bytes by SHA-256, and importing the whole graph into an empty P2 state. Not a full legacy store backup. No merge/branch/distributed semantics.
- P2 state is not checkpointed yet; WAL replay authoritative. 32 MiB journal and 65,536 events, snapshots max 65,536 entries. No runtime evidence yet.


## 11. P3 retention and physical maintenance
- A Pin is a mutable, global logical BlobId retention root (not a new object or revision). Pin/unpin are transactional version events and current pins are included in portable version bundles.
- The retained set is current legacy catalog, named legacy snapshots, all immutable non-tombstone P2 revision blobs and current pins. Tags and snapshots point into retained revision history. Superseded legacy WAL-only references are not roots.
- Physical representations and pack offsets are not stable logical identifiers. A verified GC can remove unrooted loose objects/manifests. Atomic per-pack compaction may change offsets without changing BlobId or ChunkId; pack ordinals remain contiguous.
- No implicit time/count retention or history pruning. No automatic GC. External callers must not hold uncommitted standalone writer state outside Engine locking.


## 12. P4 runtime ownership
- Logical identity, retention and on-disk formats unchanged. Per-handle options and runtime counters are not persisted.
- Version projection staging borrows the immutable old event prefix, owns appended events, copies maps, and adopts ownership only after durable commit. No pruning or persistent map introduced.
- Cached chunks are authenticated logical bytes private to one read-only session, not authority for integrity verification. Range mode explicitly selects full blob or touched-chunk authentication.

## 13. Next-work boundary
No new persistence format is certified by the integration merge. P2 checkpoint candidate must preserve canonical IDs, revision parent links, current heads, tags, pins and exact event ordinal. Derived images cannot authorize deletion or replace the WAL. Public read APIs may expose owned metadata and paginated results without changing the model. See [NEXT_WORK.md](NEXT_WORK.md).

## Application payloads (A6)
KOTM v1 is an optional caller-level canonical path/digest/size manifest with SHA-256 footer. Paths are logical case-sensitive UTF-8, not filesystem authorities. A path-derived key is domain-separated SHA-256. KOTM contents are opaque to the storage engine; preserve referenced data with actual catalog/revision references or pins. No implicit traversal or restore. All logical BlobId/RevisionId semantics unchanged.
