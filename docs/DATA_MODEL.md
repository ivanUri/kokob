# KokoB Data Model

**Status:** Proposed  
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
