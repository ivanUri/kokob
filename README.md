# KokoB

**A flexible, embedded versioned storage engine for large data that changes incrementally.**

KokoB provides a reusable storage foundation for applications that need to store large or numerous data objects, preserve history, reuse unchanged content, compare versions and restore previous states.

It is data-format agnostic and use-case agnostic. KokoB does not need to know whether bytes represent a web page, source tree, dataset, document, media asset, application state, backup or something not yet imagined.

> Store content once. Reuse it across objects and versions.

KokoB is written in Zig and developed embedded-first. Its core is intended to be usable as a library without requiring a separate server. A CLI, language bindings and optional server can be built around the same engine.

## Development status

P0–P4 are merged into `main`. The current local snapshot `3f8662a` has passed the macOS debug/release builds, unit tests, optional Zstd, stateless C ABI smoke, examples, BState tests and the available benchmark/regression harnesses. Linux crash matrices remain blocked on the Ubuntu workflow, and this is not a release or power-loss certification. See the [Phase 0 baseline](reports/verification/PHASE_00_BASELINE.md), [current execution queue](docs/NEXT_WORK.md) and [implementation status](docs/IMPLEMENTATION_STATUS.md). Do not run destructive maintenance on production data until the relevant platform and durability gates are verified.

## About

KokoB is an embedded, versioned storage engine for data with repeated content and incremental changes. It combines content-addressed storage, deduplication, immutable revisions, snapshots, integrity verification and efficient restoration behind a small, composable API.

KokoB is not an AI database, web database, backup-only tool, vector database or relational SQL database. Those are possible applications or integrations, not definitions of the core.

**GitHub Description**

Flexible embedded versioned storage engine in Zig. Content-addressed storage, deduplication, snapshots, history and restore for arbitrary data.

**Suggested topics:** zig, storage-engine, embedded-storage, versioned-storage, content-addressable-storage, deduplication, snapshot, data-versioning.

## The problem

Many systems repeatedly produce or update large collections of data: crawlers capture pages repeatedly; build systems generate artifacts across builds; data pipelines receive new records; document tools save revisions; backup systems record filesystem states; research platforms accumulate source material; applications need checkpoints and rollback.

Without a reusable storage layer, each application independently solves content identity, deduplication, version metadata, snapshot consistency, integrity, restore and space reclamation.

KokoB provides those primitives once, while leaving application-specific meaning and workflows to the application.

## Design principles

1. **Use-case agnostic:** the core stores bytes and version relationships, not industry workflows.
2. **Content-addressed:** immutable content is identified by a cryptographic digest.
3. **Immutable revisions:** committed versions are immutable; changes create new revisions.
4. **Deduplication:** identical content is stored once and referenced from multiple objects and revisions.
5. **Composable snapshots:** a snapshot captures a consistent view without copying all payloads.
6. **Binary-agnostic:** HTML, JSON, source code, images, archives and serialized state are all application-level formats.
7. **Extensible metadata:** applications may attach metadata, but the core does not depend on application-specific schemas.
8. **Embedded-first:** use the engine in-process; a server is optional.
9. **Reliability before optimization:** transaction semantics, recovery and integrity come before aggressive compression or concurrency.
10. **Bounded work:** read, restore, verification and garbage-collection costs must be measurable.
11. **Portable formats:** persistent formats need explicit versions, checksums and migration rules.
12. **Measured performance:** optimization claims require reproducible workloads.

## What KokoB stores

| Concept | Meaning |
|---|---|
| Store | A durable KokoB repository |
| Namespace | Optional logical isolation and organization |
| Object | Stable logical identity chosen by an application |
| Blob | Immutable byte content, addressed by digest |
| Chunk | Independently addressed piece of a larger blob |
| Revision | Immutable version of an object's content and metadata |
| Snapshot | Consistent point-in-time view of a namespace or selected objects |
| Manifest | Mapping from logical objects/revisions to content |
| Transaction | Group of changes committed atomically |
| Tag / reference | Named pointer to a revision or snapshot |

Applications define what an object means. It may represent a file, web resource, dataset partition, generated artifact or opaque binary payload. KokoB does not require those meanings in its core.

### Two levels of use

- **Blob API:** store, retrieve and verify immutable byte sequences.
- **Versioned object API:** assign logical identities, create revisions, compare them and snapshot groups of objects.

Higher-level adapters may add directory trees, WARC records, JSON-aware diffs, dataset partitions or application-specific metadata without changing the storage core.

## Intended applications

| Domain | Potential use |
|---|---|
| Web and crawling | Page/resource captures, crawl history, change tracking |
| Build systems | Artifact reuse, build snapshots, cache persistence |
| Data engineering | Dataset versions, incremental ingestion, rollback |
| AI and agent systems | Workspace artifacts, checkpoints, research material |
| Documents and creative tools | Revision history, project snapshots, recovery |
| Source code | Repository-like object reuse and workspace versions |
| CAD / 3D / media | Large project assets and versioned content |
| Backup and archival | Deduplication, integrity checks, point-in-time restore |
| Enterprise applications | Versioned attachments, exports and generated files |
| Scientific computing | Experiment inputs, outputs and reproducible datasets |

These are applications of the same general primitives, not separate product modes.

## Architecture

KokoB is organized into independent layers. Application concepts belong above the engine; storage mechanics belong below it.

~~~text
Applications / adapters / SDKs / CLI
                 |
                 v
             Public API
                 |
                 v
          Versioned Engine
       +---------+----------+
       |         |          |
       v         v          v
    Objects   Revisions  Snapshots
       |         |          |
       +---------+----------+
                 |
                 v
           Content Engine
        Hash / Chunk / Codec
                 |
                 v
        Transaction Manager
        WAL / Commit / Recovery
                 |
                 v
        Storage & Index Layer
         Packs / Index / Cache
                 |
                 v
          Storage Backend
          Local filesystem
~~~

### Architectural boundaries

- Public API exposes stable operations and types.
- Versioned engine manages logical objects, revisions and snapshots.
- Content engine handles hashing, chunking, deduplication and compression.
- Transaction manager handles atomic commit, recovery and writer coordination.
- Storage layer manages pack/segment layout, index and cache.
- Backend handles physical persistence.
- Adapters implement filesystem trees, web archives, JSON, datasets and other domain-specific representations.

No application adapter is required by the core. No storage backend should leak physical offsets or pack details into the public API.

### Proposed source layout

This is the target architecture, not a claim that every module already exists.

~~~text
src/
  main.zig
  api/
    store.zig
    object.zig
    revision.zig
    snapshot.zig
    transaction.zig
    reader.zig
    writer.zig
  engine/
    store.zig
    object_manager.zig
    revision_manager.zig
    snapshot_manager.zig
    manifest.zig
  core/
    digest.zig
    chunker/
    codec/
    metadata.zig
    ids.zig
  transaction/
    coordinator.zig
    wal.zig
    recovery.zig
    locking.zig
  storage/
    backend.zig
    filesystem/
    pack/
    segment/
    index/
    cache.zig
  maintenance/
    verify.zig
    gc.zig
    compaction.zig
  adapters/
    filesystem_tree/
    examples/
~~~

## API design direction

The public API should expose general storage concepts, not concepts such as agent, crawl, conversation, browser, document or dataset.

Illustrative Zig-style design sketch (not implemented API):

~~~zig
var store = try Store.open(allocator, .{ .path = "./data.kokob" });
defer store.close();

var tx = try store.beginWrite();
defer tx.rollback();

const object = try tx.objects().put(.{
    .namespace = "project-42",
    .key = "artifacts/output.bin",
    .reader = input_reader,
    .metadata = metadata_bytes,
});

const revision = try tx.commit();

const snapshot = try store.snapshots().create(.{
    .namespace = "project-42",
    .name = "checkpoint-001",
});
~~~

The final API must support streaming readers and writers so large objects do not need to fit in memory. Exact Zig signatures will be designed against Zig 0.17.1 and tested before being treated as stable.

### API requirements

- Open and close a store.
- Read and write immutable blobs.
- Create and retrieve logical objects.
- Create immutable revisions.
- Create, list and restore snapshots.
- Compare revisions.
- Attach opaque metadata.
- Stream large content.
- Batch operations in transactions.
- Verify integrity.
- Enumerate objects and revisions.
- Export and import data.
- Report storage and deduplication statistics.

## Storage strategy

The intended design is hybrid rather than delta-only:

1. Hash content and reuse exact duplicates.
2. Split large payloads into chunks; evaluate content-defined chunking such as FastCDC against fixed-size chunking.
3. Deduplicate chunks across objects and revisions.
4. Pack small chunks into larger sequential files to avoid excessive filesystem metadata and random I/O.
5. Compress chunks independently when savings justify CPU cost.
6. Represent revisions and snapshots as immutable manifests referencing shared content.
7. Use delta encoding only when benchmarks show a net benefit and restore cost remains bounded.

Logical object identity, content identity and physical location remain separate. An index maps content IDs to physical locations and must be rebuildable from committed storage records.

## Transaction and durability model

The intended first production-capable model is:
- One writer at a time.
- Multiple readers with documented visibility semantics.
- Write-ahead or append-only transaction records.
- A durable commit marker.
- Recovery that discards incomplete transactions.
- Atomic publication of committed manifests.
- Checksums for records and content.
- Explicit sync/durability options.
- Crash and fault-injection testing.

Multi-writer transactions, MVCC and distributed coordination are deferred until the single-writer model is correct and benchmarked.

## Current implementation: prototype v0.2.0

The current code is a small local prototype, not the target architecture and not production-ready. The repository toolchain is pinned to Zig 0.17.1.

| Capability | Status |
|---|---|
| Zig build and CLI | Present |
| SHA-256 content identifier | Present |
| Typed logical/content ID primitives | Present |
| Versioned binary record codec | Present (format v2, 64-byte header, CRC32 + SHA-256 chain; not yet used as durable segment format) |
| Immutable whole-payload object storage | Present |
| Exact-payload deduplication | Present |
| Working manifest | Present |
| Named manifest snapshots | Present |
| Restore working manifest | Present |
| Retrieve object by key | Present |
| Basic integrity verification | Present |
| Zig 0.17.1 `std.Io` filesystem migration | Present |
| Chunking and pack storage | Not implemented |
| Transaction/WAL/recovery | Not implemented |
| Atomic commits | Not implemented |
| Concurrent access | Not implemented |
| Garbage collection | Not implemented |

Do not use the prototype as the only copy of important data. Its text manifest and direct file writes are temporary implementation details, not a stable on-disk format.

See [Implementation Status](docs/IMPLEMENTATION_STATUS.md) for the exact completed/incomplete checklist and next implementation step.\n\n## Roadmap

### Phase 0 — Product and format design
- [x] General-purpose, domain-neutral product definition.
- [x] Separate logical object, revision, content and physical identities.
- [x] Define Store, Namespace, Object, Blob, Revision, Snapshot, Tag and Transaction.
- [x] Define layered architecture and module boundaries.
- [ ] Finalize key encoding, metadata representation and deletion semantics.
- [ ] Finalize binary format and durability decisions.

### Phase 1 — Reliable storage foundation
- [ ] Versioned binary record format.
- [ ] Transaction log and commit protocol.
- [ ] Atomic publication of committed metadata.
- [ ] Recovery after process interruption.
- [ ] Single-writer cross-process locking.
- [ ] Multiple-reader committed-state semantics.
- [ ] Fault-injection and end-to-end tests.
- [ ] Full integrity verification.

**Exit:** interrupted operations recover deterministically; incomplete transactions are never exposed as committed.

### Phase 2 — Content storage
- [ ] Streaming reader/writer API.
- [ ] Chunker interface.
- [ ] Benchmark fixed-size and FastCDC.
- [ ] Content-addressed chunk storage.
- [ ] Append-only pack writer/reader.
- [ ] Rebuildable content index.
- [ ] Per-chunk Zstandard compression.
- [ ] Cross-object and cross-revision deduplication.
- [ ] Storage statistics.

### Phase 3 — Versioned object engine
- [ ] Namespaces and logical objects.
- [ ] Immutable revisions and manifests.
- [ ] Namespace and explicit-set snapshots.
- [ ] History and version diff.
- [ ] Restore and export.
- [ ] Opaque metadata.
- [ ] Tags and references.

### Phase 4 — Maintenance and performance
- [ ] Safe mark-and-sweep garbage collection.
- [ ] Pack compaction.
- [ ] Cache and index optimization.
- [ ] Read concurrency.
- [ ] Benchmark suite and regression tracking.
- [ ] Format verification and repair tooling.

### Phase 5 — Stable developer experience
- [ ] Stable Zig API.
- [ ] CLI and machine-readable output.
- [ ] C ABI.
- [ ] Documentation and examples.
- [ ] Import/export and format migration support.

### Phase 6 — Optional integrations
- [ ] Filesystem tree adapter.
- [ ] Web archive adapter.
- [ ] Dataset/artifact adapter.
- [ ] JSON/document convenience adapter.
- [ ] Rust and Node.js bindings.
- [ ] Optional server and remote backend.

Multi-writer MVCC, distributed replication, SQL, vector search, mandatory delta encoding and domain-specific schemas are deferred until justified by real workloads.

## Benchmark methodology

Evaluate many small objects, a few large objects, repeated versions with small changes, random changes across large files, highly duplicated datasets, incompressible content and mixed metadata/payload workloads.

Measure ingest/read/restore throughput, P50/P95/P99 latency, logical-to-physical storage ratio, deduplication ratio, CPU, peak memory, index size, recovery time and garbage-collection cost.

Publish hardware, OS, filesystem, Zig version, build mode, dataset generation method and configuration with every result.

## Project relationships

KokoB is independent within the Koko ecosystem:
- Koko Runtime may use it for browser and crawl artifacts.
- Koko Observatory may use it for observations and historical captures.
- Other applications may use it without adopting any Koko project.

No Koko product or AI framework is required to use KokoB.

## Contributing

Useful early contributions include storage-format review, transaction and crash-consistency analysis, chunking benchmarks, cross-platform Zig testing, API review and performance profiling.

Correctness, portability and data safety take precedence over optimization.

## License

MIT. See LICENSE.

## Development continuation

See [Implementation Handoff](docs/IMPLEMENTATION_HANDOFF.md) for the ordered P0 exit gate, P1–P4 implementation tasks, known limitations and session continuation protocol. P0 passed its documented historical exit gate. P1–P4 are now merged; integrated verification is pending.


## Reliable local store and integrity verification

The P0 Reliable Local Store implementation is verified on Linux, macOS and Windows. Linux additionally runs the process-kill recovery and deterministic persistence-boundary matrix. POSIX cross-process writer contention is tested on Linux/macOS; Windows uses a native `LockFileEx` contention test.

### Verify a store

```sh
kokob verify [store]
kokob verify --json [store]
```

Verification is read-only. It does not remove temporary files, rewrite checkpoints, truncate WAL tails or repair objects. If a final WAL tail is torn or contains an incomplete transaction, the result is `recovery_required`; opening the store with a writer performs the supported recovery.

The JSON report includes reachable/physical/orphan object counts, stale temporary files, missing and corrupt references, unexpected namespace entries, invalid checkpoint slots, checkpoint-image fallback and `directory_sync_supported`.

| Exit code | JSON status | Meaning |
|---:|---|---|
| 0 | `healthy` | WAL, reachable objects and namespaces verify cleanly |
| 1 | `operational_error` | I/O, permission, or other operational failure |
| 2 | `recovery_required` | A recoverable final WAL tail is present; verify did not modify it |
| 3 | `corrupt` | Authoritative WAL/object corruption, missing reachable data, or unexpected namespace entries |
| 4 | `degraded` | Stale atomic temporary files, invalid derived checkpoint slots/image fallback, or unsupported directory sync capability |

A bad derived checkpoint is not treated as authoritative WAL corruption: the engine falls back to WAL replay and reports the checkpoint issue as degraded. The WAL remains authoritative.

### Reachability and orphan policy

Integrity roots are the current catalog and the named snapshots in the committed snapshot registry. References appearing only in superseded historical WAL operations are not roots and do not promise historical object restoration. An orphan is a physical object outside those current roots. Orphan classification is diagnostic only: KokoB does not delete or garbage-collect orphans. Garbage collection requires a separate, explicit retention and mark-and-sweep design.

### Platform durability contract

POSIX directory metadata sync is supported on Linux and macOS. Windows directory metadata flush is currently unsupported. On Windows, `directory_sync_supported` is `false` and verification reports `degraded`; file sync must not be interpreted as a guarantee that directory-entry changes survive power loss. Process-kill recovery tests are not power-loss tests.

### Bounded resources

- WAL segment: 64 MiB in production builds.
- Individual object read: 1 GiB maximum.
- Transaction/batch: at most 4,096 operations and 60 MiB aggregate payload.
- Integrity diagnostics: fixed cap of 128 entries; truncation is reported.
- The 4 KiB segment budget and crash-only commands are enabled only by `-Dcrash-hooks=true`.


## Packed Content Engine (P1, unverified implementation)
```sh
zig build
kokob put-chunked key input.bin .kokob
kokob put-fixed key input.bin .kokob
kokob get key restored.bin .kokob
kokob verify --json .kokob
# Optional compression, requires compatible system libzstd:
zig build -Dzstd=true
kokob put-zstd key input.bin .kokob
```
Legacy `put` stays loose. Packed objects use the same SHA-256 in WAL/catalog. New readers accept v1; older binaries cannot read new formats. Compressed records require codec-enabled binary. No automatic migration/deletion. Verify JSON reports referenced/physical chunk bytes, dedup/compression ratio, pack utilization and metadata; physical counts include loose and packed representations.

See `scripts/test-p1-crash.sh` and `scripts/benchmark-p1.py`. Neither was run in this batch; no performance or exit-gate claim. See [Implementation Status](docs/IMPLEMENTATION_STATUS.md).


## Versioned Object Engine (P2, unverified implementation)

P2 introduces an explicit namespaced version API. Legacy commands continue to operate on the legacy catalog; do not mix old binaries with stores containing P2 operations.

```sh
kokob version .kokob namespace project
kokob version .kokob put project document input.bin
kokob version .kokob history project document
kokob version .kokob head project document
kokob version .kokob snapshot project baseline
kokob version .kokob put project document edited.bin metadata.bin
kokob version .kokob restore project baseline
kokob version .kokob get project document restored.bin
kokob version .kokob export ./version-bundle
kokob version ./other-store import ./version-bundle
kokob verify --json .kokob
```

Other commands: `namespaces`, `objects <namespace>`, `put-loose <namespace> <key> <file> [metadata]`, `delete <namespace> <key> [metadata]`, `revision <revision-id>`, `get-revision <revision-id> <output>`, `restore-revision <namespace> <key> <revision-id>`, `snapshot-set <namespace> <name> <revision-id>...`, `snapshots <namespace>`, `snapshot-info <namespace> <name>`, `tag <namespace> <name> revision|snapshot <id>`, `untag <namespace> <name>`, `tags <namespace>`, `diff <revision-id> <revision-id>`, `diff-snapshots <namespace> <name> <name>`.

IDs printed as lowercase hex; metadata returned as hex to preserve opaque bytes. History retained after deletion/restore. Full namespace restore clears unlisted heads; explicit-set restore overlays selected objects. Bundle exports P2 graph and logical blobs, not legacy catalog or whole store. Import requires empty P2 graph and exclusively controlled bundle directory. No GC or history pruning.

P1/P2 build, tests, benchmarks and crash matrices have not been run in this batch. See implementation handoff and `scripts/test-p2-crash.sh`.


## Maintenance Engine (P3, unverified implementation)

Always inspect a dry-run before applying destructive changes. Use a compatible binary and backup first. The token must match the recomputed plan under the exclusive writer lock.

```sh
# Read-only plan; emits JSON token and action list
kokob maintenance .kokob gc
kokob maintenance .kokob gc --apply <token>
# Separate chunk compaction after manifest sweep
kokob maintenance .kokob compact
kokob maintenance .kokob compact --apply <token>
# Recognized stale temp cleanup
kokob maintenance .kokob cleanup
kokob maintenance .kokob cleanup --apply <token>
# Keep a blob independently of an object
kokob maintenance .kokob pin <sha256>
kokob maintenance .kokob pins
kokob maintenance .kokob unpin <sha256>
# Explicit repair (verify first)
kokob verify --json .kokob
kokob maintenance .kokob recover-tail --apply
kokob maintenance .kokob repair-checkpoints --apply
kokob maintenance .kokob repair-blob <sha256> source.bin --apply
# Representation migration (copy-only default)
kokob maintenance .kokob migrate-blob <sha256> --apply
kokob maintenance .kokob migrate-blob <sha256> --apply --retire-loose
```

GC preserves all P2 historical revisions, current legacy state/snapshots and pins. Compaction marks every surviving manifest, rewrites individual packs atomically and preserves ordinals, including empty packs. It does not consolidate pack files across ordinals. Repair does not salvage corrupted authoritative WAL/packs/manifests. Destructive commands require supported directory sync; Windows can plan but not apply. A failed or interrupted operation can require re-open and a fresh plan. No automatic GC, no retention pruning. See `scripts/test-p3-crash.sh` and implementation handoff. No P3 tests, benchmarks, or CI checks were run in this batch.


## Performance and Zig SDK (P4 core, unverified)
```sh
# Each group of 16 keys is a single durable transaction.
# Arguments: checkpoint interval, batch size, layout, WAL handle reuse.
kokob perf .kokob ingest 16 16 packed 1 key1 input.bin key2 other.bin
# cache MiB, key, offset, length, repetitions, integrity mode
kokob perf .kokob read 8 key1 0 4096 100 chunks
kokob perf .kokob checkpoint
zig build example -- /tmp/kokob-example input.bin output.bin
zig build -Dc-abi=true
```
The Zig module `kokob` provides candidate `Store` API (see `src/kokob.zig` and `examples/basic.zig`). Caller owns allocator and Io; each handle is single-threaded, independent shared-lock readers coexist, no writer overlap. Close once; free owned buffers before close. Default checkpoints per commit, cache and handle reuse disabled. Strict full range verifies all bytes; touched-chunk mode is weaker for packed data. WAL durability unchanged. The optional C identity helper library/header is **not** a full storage C ABI.

See `scripts/benchmark-p4.py` and `scripts/test-p4-crash.sh`. No build/tests/benchmark/CI inspection was performed for P4. P1–P4 exit gates OPEN. Remaining P4: full P2 checkpoint optimization, deeper index/layout benchmarking, full storage C ABI, measured validation and API stability.

## Experimental version checkpoint (A1, unverified)
```sh
kokob perf .kokob version-checkpoint-create --apply
kokob perf .kokob version-checkpoint-inspect
``
Explicit creation writes a derived KOVC journal sidecar at the selected WAL checkpoint; inspect compares it against independent WAL prefix and suffix replay. Normal recovery remains WAL-only; no default checkpoint change or speedup claim. Requires directory-sync support for creation. Missing, corrupt, stale or divergent candidate cannot change live state. See [NEXT_WORK.md](docs/NEXT_WORK.md) and `scripts/test-version-checkpoint-crash.sh`. No tests run.

## SDK queries and offline tools (A2–A8, unverified)
The Zig facade includes listNamespaces, listObjects, listVersionSnapshots, listTags, snapshotMembers, historyPage, getRevision, getHead, getSnapshotMetadata, detailedDiff and previewRestore. Free page/metadata allocations with the allocator used to open the store; cursors are scoped to query and version journal. Preview does not change state.

```sh
kokob format capabilities
kokob format inspect <file>
kokob format bundle <directory>
kokob perf .kokob replay
zig build example-artifact -- <fresh-store> logical/path <input-file>
zig build example-state -- <fresh-store> <before-file> <after-file>
python3 scripts/benchmark-a7.py --bin ./zig-out/bin/kokob
```
The inspector validates individual files, not store-wide WAL authority; use verify for the latter. Metrics are session counters. KOTM helpers and examples are application-level, not automatic restore or GC references. C identity ABI remains stateless; see [C ABI contract](docs/C_ABI_CONTRACT.md). No A-group tests or benchmarks run. See [NEXT_WORK.md](docs/NEXT_WORK.md) for remaining validation gates.

## System benchmark and end-to-end workload test

`scripts/benchmark-system.py` creates a deterministic nested workspace, runs multiple checkpoints, validates added/modified/deleted files, restores the final snapshot, runs `verify --json`, and records host/process metrics in JSON. It uses only the Python standard library.

```sh
python3 scripts/benchmark-system.py \
  --bin ./zig-out/bin/kokob \
  --files 128 --min-bytes 256 --max-bytes 16384 --rounds 4 \
  --output system-benchmark.json
```

The report includes OS, CPU, RAM, disk capacity, Zig/Python versions, wall time, parent/child CPU time, child peak RSS, throughput, revision reuse, store size, restore content equality and integrity status. Results are workload and filesystem dependent; they are not cold-cache or release-certification measurements.


## Foundational design principle

**Data is universal. Semantics belong to applications.** KokoB is an independent, general-purpose embedded versioned storage engine. Applications define their own data semantics and lifecycle states using generic objects, revisions, snapshots and opaque metadata. No reference application dictates core architecture. See [Foundational architectural invariant](docs/ARCHITECTURE.md#11-foundational-architectural-invariant).

## Correctness/recovery hardening — 2026-12-13

The hardening branch stores BState's full manifest as an authenticated KokoB
revision. Snapshot metadata is a small pointer, and the manifest revision is
explicit snapshot membership. Loading is bounded and paginated; the former
500-entry limit is now 65,535 entries with a 64 MiB manifest limit. Base reuse
uses binary search. MCP rejects unknown fields and executable overrides, and
session runs leave an atomic durable phase journal.

Measured 1,000- and 10,000-file evidence, plus open durability gates, is in
[`HARDENING_01_CORRECTNESS_SCALE.md`](reports/verification/HARDENING_01_CORRECTNESS_SCALE.md).

## Windows Phase 13 completion and release status

At implementation commit `20bc28036af6602a6fbc9a522637ba28dac3159e`, the
reusable Windows verification runner recorded 25 PASS, 0 FAIL and 4 BLOCKED.
Native BState exact reconstruction passed through 10,000 retained
checkpoints. Reusing the WAL handle reduced the 1,000-checkpoint workload by
57.5% without changing durability policy. SE13/SE14 research verification
reached 100,000 objects.

This branch is not release-certified: Zstd is unavailable on the host,
Windows directory sync remains degraded, process-kill is not power-loss
evidence, and the current version journal bounds longer histories. Details are
in [`reports/RELEASE_READINESS.md`](reports/RELEASE_READINESS.md) and
[`reports/performance/BSTATE_LONGRUN_SCALABILITY.md`](reports/performance/BSTATE_LONGRUN_SCALABILITY.md).
