# KokoB

**A Zig-native, embedded versioned storage engine for large data that changes incrementally.**

KokoB explores a simple idea: applications should be able to keep many logical versions of large objects without storing a complete duplicate every time. It is designed as a reusable storage foundation for web archives, crawler output, datasets, documents, source trees, binary assets, backups and other versioned content.

> **Store the change, not the copy.**

KokoB is an independent project in the Koko ecosystem. It is not limited to browser or web data, and it is not intended to replace a general-purpose relational database.

---

## About

KokoB is an experimental embedded storage engine written in Zig. Its long-term goal is to combine content-addressed storage, deduplication, snapshots, version history, integrity verification and efficient restoration behind a small native API.

The project is being developed embedded-first: applications should be able to link the engine directly without operating a separate database server. A standalone server and remote protocol may be added later, once the storage format and local reliability guarantees are mature.

**Repository description / GitHub About:**

> Embedded versioned storage engine in Zig for large, incrementally changing data. Content-addressed storage, deduplication, snapshots and fast restore.

**Topics:** `zig`, `storage-engine`, `embedded-database`, `content-addressable-storage`, `deduplication`, `snapshot`, `versioning`, `delta-storage`

---

## Why KokoB?

Many applications repeatedly store large objects that are mostly unchanged between versions:

- A crawler captures the same pages repeatedly, while only a small part of each page changes.
- A dataset receives new or corrected records over time.
- A document or project has many revisions.
- A backup contains files and blocks already present in earlier snapshots.
- A binary artifact is rebuilt even though most of its content remains identical.

Traditional application code often makes each team solve object storage, hashing, deduplication, version metadata, history, integrity checks and restoration independently.

KokoB aims to provide these capabilities as one reusable storage layer.

### Design principles

1. **Content-addressed:** immutable payloads are identified by their cryptographic digest.
2. **Versioned:** logical objects can have multiple named or numbered versions.
3. **Deduplicated:** identical content is stored once and referenced by multiple versions.
4. **Binary-agnostic:** the core stores bytes; it does not need to understand HTML, JSON, source code or image formats.
5. **Embedded-first:** use it as a library without requiring a server.
6. **Integrity before cleverness:** durability, recovery and verifiable data take priority over aggressive compression.
7. **Bounded restore cost:** version history must not require replaying an unbounded chain of deltas.
8. **Measured performance:** every optimization must be supported by reproducible benchmarks.

---

## Intended use cases

| Use case | What KokoB could provide |
|---|---|
| Web crawling and archives | Store page captures, resources and crawl history |
| API and JSON history | Keep versions of large responses and retrieve changes |
| AI datasets | Version dataset artifacts and reuse unchanged content |
| Documents and project files | Snapshots, history and restoration |
| Source trees and build artifacts | Reuse identical content across revisions |
| CAD / 3D project assets | Preserve versions of large project data |
| Backup and artifact pipelines | Deduplicate repeated content and verify integrity |
| Application state | Persist named versions of binary or serialized state |

KokoB is a storage primitive, not a crawler, backup scheduler, document editor, vector database or SQL database. Higher-level applications can build those workflows on top of its API.

---

## Architecture

### Source layout

```text
src/
  main.zig                 CLI entry point only
  engine.zig               Public orchestration facade (Engine)
  core/
    hash.zig               Content digest primitives
    key.zig                Logical-key and snapshot-name validation
  storage/
    layout.zig             On-disk directory layout
    manifest.zig           Working manifest read/update
    object_store.zig       Immutable content-addressed objects
    snapshot_store.zig     Snapshot create/list/restore
```

The CLI calls the `Engine` facade. The engine coordinates storage modules; storage modules do not depend on CLI code. Keep format-specific adapters outside the storage core.


The planned architecture separates logical versions from immutable physical content.

```text
Applications / SDK / CLI
          |
          v
     KokoB Core API
          |
   +------+-------+----------------+
   |              |                |
   v              v                v
 Object Store  Version Manager  Metadata / Index
   |              |                |
   +--------------+----------------+
                  |
                  v
          Storage & Recovery
                  |
                  v
            Local Disk / NVMe
```

### Planned core components

- **Ingestion:** accept bytes and logical object identifiers.
- **Chunking:** split large content into stable chunks; evaluate content-defined chunking such as FastCDC.
- **Hashing:** calculate content identifiers and verify data.
- **Object store:** write immutable chunks or objects and reuse existing content.
- **Version manager:** maintain manifests, snapshots and parent/version relationships.
- **Diff and restore:** identify changes and reconstruct a requested version.
- **Compression:** compress chunks independently where beneficial.
- **Index:** map logical keys and versions to stored content.
- **Recovery:** use a write-ahead log or another explicitly specified commit protocol.
- **Garbage collection:** reclaim unreferenced objects safely.

### Important storage design choice

KokoB should not blindly delta-encode every object. The intended design is hybrid:

- Exact content deduplication for identical payloads.
- Chunk-level sharing for objects with unchanged regions.
- Delta encoding only when it is cheaper than storing another chunk.
- Periodic checkpoints or bounded delta depth to keep reads and restores fast.

The engine should optimize the complete lifecycle—ingest, read, restore, verify and reclaim—not storage ratio alone.

---

## Current implementation: v0.1 foundation

The current code is an early local prototype. It establishes the repository, build, CLI and first content-addressed object workflow.

| Capability | Current state |
|---|---|
| Zig build configuration | Added; Zig 0.15.2 target |
| SHA-256 content identifier | Implemented |
| Immutable full-payload objects | Implemented |
| Exact-payload deduplication | Implemented |
| Working manifest | Implemented |
| Named manifest snapshots | Implemented |
| Restore working manifest | Implemented |
| Retrieve an object by key | Implemented |
| Verify object hashes referenced by working manifest | Implemented |
| Basic unit tests | Added, execution not yet confirmed by CI |

### Current limitations — read before using

This is **not production-ready and must not be used as the sole copy of important data**.

- The current deduplication is at whole-payload granularity. Chunking and incremental delta storage are not implemented yet.
- Manifest updates are direct file writes; atomic commit and crash recovery are not implemented.
- Concurrent writers are unsupported.
- Snapshot creation is a manifest copy, not a transactional database commit.
- The current verification command checks references in the working manifest; it does not yet comprehensively audit every snapshot and object.
- Garbage collection, compression, encryption, replication and network access are not implemented.
- The current CLI and build have not yet been validated by a confirmed successful CI run.

The v0.1 code is a starting point for design validation, not a durability guarantee.

---

## CLI

Requires Zig 0.15.2.

Build:

```sh
zig build
```

Initialize a local store:

```sh
zig build run -- init .kokob
```

Store a file under a logical key:

```sh
zig build run -- put homepage ./index.html
```

Create and list snapshots:

```sh
zig build run -- snapshot version-001
zig build run -- list
```

Store a changed version and create another snapshot:

```sh
zig build run -- put homepage ./index-v2.html
zig build run -- snapshot version-002
```

Restore a snapshot and retrieve the current working object:

```sh
zig build run -- restore version-001
zig build run -- get homepage ./restored.html
```

Verify objects referenced by the working manifest:

```sh
zig build run -- verify
```

The CLI is evolving. Check `kokob --help` or the usage output in the current source before relying on command-line compatibility.

---

## On-disk layout (v0.1)

```text
.kokob/
  objects/
    <first-two-hex>/
      <sha256>
  state/
    working.manifest
  snapshots/
    <snapshot-name>.manifest
```

Objects are immutable and addressed by SHA-256. The manifest maps a logical key to an object digest. A snapshot copies the manifest; it does not copy the underlying payloads.

This is an initial layout, not yet a versioned public storage-format specification. Format compatibility and migration rules must be defined before production use.

---

## Roadmap

The roadmap is deliberately staged. Reliability comes before advanced compression or distributed features.

### P0 — Correctness and durability

- [ ] Confirm clean build and tests on Zig 0.15.2.
- [ ] Add end-to-end CLI tests: init, put, snapshot, get, restore and verify.
- [ ] Define and document manifest and object format.
- [ ] Make manifest commits atomic.
- [ ] Design and implement WAL or an equivalent recoverable commit protocol.
- [ ] Add crash/fault-injection tests around every write boundary.
- [ ] Verify all snapshots and all referenced objects.
- [ ] Reject malformed manifests, invalid digests and unsafe paths.
- [ ] Specify single-writer behavior and locking.

**Exit criteria:** after simulated process interruption, the store reopens to a consistent committed state; acknowledged writes meet the documented durability contract.

### P1 — Efficient content storage

- [ ] Introduce chunked objects.
- [ ] Evaluate FastCDC/content-defined chunking against fixed-size chunking.
- [ ] Deduplicate identical chunks across keys and versions.
- [ ] Add per-chunk compression using Zstandard.
- [ ] Record chunk references in version manifests.
- [ ] Add storage accounting and deduplication statistics.

**Exit criteria:** representative workloads show measurable space savings without unacceptable ingest or read regressions.

### P2 — Version engine

- [ ] Version history per logical key.
- [ ] Snapshot listing and metadata.
- [ ] Compare versions and report changed chunks.
- [ ] Restore any retained version.
- [ ] Checkpoints and bounded reconstruction depth.
- [ ] Safe garbage collection of unreferenced chunks.
- [ ] Retention policies.

**Exit criteria:** arbitrary retained versions can be restored correctly with bounded and measured read amplification.

### P3 — Embedded database API

- [ ] Stable Zig library API.
- [ ] Open, close, put, get, snapshot, history, diff and restore.
- [ ] Iteration and batch ingestion.
- [ ] Read concurrency.
- [ ] Explicit writer and transaction semantics.
- [ ] C ABI for integration from other languages.
- [ ] API and on-disk format compatibility policy.

**Exit criteria:** applications can embed KokoB without depending on the CLI or internal implementation details.

### P4 — Performance and scale

- [ ] Reproducible benchmark suite.
- [ ] Large object and small object workloads.
- [ ] Sequential and random read/write tests.
- [ ] P50/P95/P99 latency measurements.
- [ ] Memory usage and cache behavior.
- [ ] Compaction and garbage-collection benchmarks.
- [ ] NVMe and ordinary SSD comparisons.
- [ ] Performance regression tracking.

**Exit criteria:** publish workload-specific results against simple baselines such as full-copy plus Zstandard and existing content-addressed tools.

### P5 — Integrations and tooling

- [ ] CLI usability and machine-readable output.
- [ ] C and Rust bindings.
- [ ] Node.js integration where useful.
- [ ] Web crawler and WARC ingestion adapter.
- [ ] JSON/document convenience layer.
- [ ] Import/export and backup tooling.

### P6 — Optional server and advanced capabilities

- [ ] Optional network service.
- [ ] Authentication and access control.
- [ ] Remote clients and transfer protocol.
- [ ] Replication and backup coordination.
- [ ] Encryption at rest.
- [ ] Operational metrics and observability.

These are later-stage possibilities, not commitments for the first stable release.

---

## Benchmark philosophy

KokoB should not claim to be faster or smaller than existing systems without reproducible evidence.

Initial comparison targets:

- Full-copy storage with Zstandard.
- Content-defined chunking with a simple manifest/index.
- Restic or Kopia for backup-oriented workloads.
- Git or other versioned object stores for source-like workloads.
- SQLite for metadata/index workloads where relevant.

Measure:

1. Ingest throughput (MiB/s and objects/s).
2. Read and restore throughput.
3. P50/P95/P99 operation latency.
4. Physical bytes stored versus logical bytes.
5. Deduplication ratio.
6. CPU and peak memory.
7. Recovery time after interrupted writes.
8. Correctness of restored content.

Benchmarks must disclose dataset, object sizes, change pattern, hardware, filesystem, Zig version, build mode and configuration.

---

## Non-goals

KokoB is not initially intended to be:

- A relational SQL database.
- A vector database.
- A crawler or browser engine.
- A general-purpose distributed database.
- A replacement for every backup product.
- A format-specific editor for HTML, JSON, CAD or media.

The core remains binary-agnostic. Format-aware adapters belong above the storage engine.

---

## Technology

- **Language:** Zig
- **Initial toolchain target:** Zig 0.15.2
- **Initial digest:** SHA-256
- **Planned compression:** Zstandard
- **Planned chunking research:** FastCDC and fixed-size chunking
- **Initial deployment model:** embedded, single local store

Dependencies should remain limited. Each dependency must justify its maintenance, portability and performance cost.

---

## Relationship to the Koko ecosystem

KokoB is independent and reusable.

- **Koko Runtime** can store crawl captures, page resources and browser-derived artifacts.
- **Koko Observatory** can retain website observations and compare changes over time.
- **Other crawlers** can use KokoB without adopting Koko Runtime.
- **AI and data pipelines** can version source artifacts before indexing or embedding them.

No Koko project should be required to use KokoB.

---

## Contributing

Early contributions that are especially useful:

- Storage format review.
- Crash consistency and fault-injection tests.
- Chunking and deduplication benchmarks.
- Cross-platform Zig 0.15.2 testing.
- Memory and I/O profiling.
- API design review.

Please include reproducible steps and benchmark details with performance claims. Correctness and data safety take precedence over optimization.

## License

MIT. See [LICENSE](LICENSE).
