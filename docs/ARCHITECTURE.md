# KokoB Architecture

## Goals

KokoB is an embedded-first, binary-agnostic versioned storage engine. The architecture separates the public engine API, storage orchestration, content primitives and persistence details.

## Dependency direction

```text
CLI / future SDKs
       |
       v
   Engine facade
       |
       +------ Core primitives
       |       +-- key validation
       |       +-- content hashing
       |
       +------ Storage modules
               +-- store layout
               +-- manifest
               +-- immutable object store
               +-- snapshot manager
```

Rules:
- Core modules must not import the CLI or filesystem layout.
- Storage modules must not import the CLI.
- The engine facade coordinates modules and owns the store root.
- Format-specific features (HTML parsing, JSON patching, WARC) belong in adapters above the core.
- Public APIs should return errors; only the CLI formats user-facing messages.

## Current modules

| Module | Responsibility |
|---|---|
| `src/main.zig` | Argument parsing and CLI output |
| `src/engine.zig` | Embedded orchestration facade |
| `src/core/hash.zig` | SHA-256 content identifiers |
| `src/core/key.zig` | Safe logical key/name validation |
| `src/storage/layout.zig` | Store directory layout and initialization |
| `src/storage/manifest.zig` | Working manifest parsing and updates |
| `src/storage/object_store.zig` | Immutable whole-object storage and verification |
| `src/storage/snapshot_store.zig` | Manifest snapshot lifecycle |

## Storage model today

- Objects are immutable and addressed by SHA-256.
- A working manifest maps logical keys to object digests.
- A named snapshot stores a copy of the working manifest.
- Multiple keys or snapshots can reference the same object digest.
- The current manifest format is a simple line-oriented text format.

This is a prototype format. It is not yet a stable compatibility contract.

## Intended evolution

1. **Durability boundary:** introduce atomic manifest replacement, WAL/commit records and recovery.
2. **Chunk layer:** split large payloads into independently addressed chunks.
3. **Version graph:** snapshots reference immutable manifests; add bounded reconstruction and history.
4. **Index layer:** introduce an index abstraction only after benchmarks show manifest scans are insufficient.
5. **Maintenance:** compaction and mark-and-sweep garbage collection after reference semantics are stable.
6. **Concurrency:** define writer locking and read consistency before allowing concurrent writers.
7. **Adapters:** WARC, JSON, crawler and application integrations remain outside the storage core.

## Decisions intentionally deferred

- No SQL engine.
- No vector search.
- No network server or replication in the first milestones.
- No delta chain until restore-cost limits and checkpoint policy are benchmarked.
- No custom compression algorithm; evaluate Zstandard.
- No stable on-disk format promise before recovery and migration design.

## Reliability warning

The current implementation is a local prototype. Writes are not yet transactional or crash-safe, concurrent writers are unsupported, and garbage collection is absent. Do not use it as the only copy of important data.
