# KokoB

KokoB is an embedded, content-addressed versioned storage engine written in Zig.

The first milestone focuses on a small, inspectable local engine:
- content-addressed immutable objects (SHA-256)
- a mutable working manifest
- named snapshots
- restore and integrity verification
- a CLI that can be used without a server

KokoB is not a general-purpose SQL database and does not claim transactional/concurrent-writer guarantees yet.

## Status

**v0.1 foundation in progress.** The initial implementation is intentionally single-process and local-filesystem based.

## Build

Requires Zig 0.15.2.

```sh
zig build
zig build run -- init .kokob
```

## Planned commands

```sh
kokob init [store]
kokob put <key> <file> [store]
kokob snapshot <name> [store]
kokob list [store]
kokob get <key> <output-file> [store]
kokob restore <snapshot> [store]
kokob verify [store]
```

## On-disk layout

```
.kokob/
  objects/<first-two-hex>/<sha256>
  state/working.manifest
  snapshots/<name>.manifest
```

Objects are immutable and addressed by their SHA-256 digest. Manifests map logical keys to object digests. Snapshots copy the manifest, not the underlying payloads.

## Non-goals for v0.1

- network server / replication
- SQL or vector search
- concurrent writers
- automatic garbage collection
- encryption and compression

These require explicit format and durability design before being added.
