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


## ADR-017 — Multi-segment WAL and global sequence

**Status:** Accepted; initial implementation in progress

- Segment names are monotonically numbered.
- Record sequence is global across segment files.
- Each new segment starts with the next global sequence and previous segment footer digest.
- A transaction must fit in one segment; reserve the complete encoded footprint before Begin. Rotation is permitted only between transactions.
- Recovery rejects sequence gaps, invalid hash-chain links and malformed footers; it truncates torn tails and drops incomplete transaction tails.

## ADR-018 — Storage backend contract

**Status:** Accepted; initial implementation in progress

- LogStore depends on readAll/create/writeAt/truncate/sync and store-lock operations.
- Filesystem backend is used by Engine.
- Deterministic in-memory backend is used to fault-test the same LogStore implementation.
- Backend writeAt must preserve append offsets; sync defines the durable boundary; truncate must itself be durable before recovery continues.

## ADR-019 — Engine catalog authority

**Status:** Accepted; initial implementation in progress

- WAL is the authority for committed catalog state.
- Engine put writes and syncs immutable blob bytes before appending a committed state mutation.
- In-memory state is published only after durable Commit.
- Snapshot operations are logged and materialized files can be recreated during replay.
- Legacy text manifest is import-only; new mutations do not rewrite it.

## ADR-020 — Checkpoint validation before acceleration

**Status:** Accepted; initial implementation in progress

- Alternating checkpoint slots store generation, last committed sequence, digest and transaction/operation counts.
- Startup validates the checkpoint anchor against the WAL.
- Until a materialized catalog image is persisted and atomically tied to the checkpoint, startup performs full replay. Correctness takes priority over faster recovery.


## ADR-021 — Atomic publication and directory durability

**Status:** Implemented on POSIX; Windows directory flush deferred.

- Publish immutable objects and checkpoint/snapshot files through temporary atomic files.
- Sync file contents before link/replace.
- Sync the containing directory after namespace changes on Linux, macOS and FreeBSD.
- Windows directory metadata flush is not claimed by this implementation.

## ADR-022 — Catalog checkpoint image

**Status:** Implemented; CI pending.

- Catalog image is a versioned, bounded binary payload with CRC32.
- Image stores the exact WAL checkpoint anchor and materialized catalog bytes.
- On open, image is accepted only when every anchor field matches the validated checkpoint.
- Recovery applies only the committed suffix after the checkpoint; missing or invalid image triggers full replay.
- Segment prefix is still scanned for hash-chain integrity.


## ADR-023 — Bounded multi-operation transaction API

**Status:** Implemented.

- Reserve the full transaction footprint before writing Begin.
- Bound operation count to 4,096 and aggregate payload to 60 MiB (also constrained by segment size).
- Reject commit if actual operation count or payload bytes differ from the reservation.
- Engine validates and stages all catalog mutations before WAL commit, then publishes the resulting state with one pointer swap after durable Commit.
- Snapshot files are derived materializations; a failed post-commit publication poisons the Engine so reopen/replay can repair it.

## ADR-024 — Shared readers and exclusive writer

**Status:** Implemented; cross-process integration test pending.

- A writable Engine holds an exclusive lock for its lifetime.
- Read-only Engine instances hold shared locks and may coexist.
- Writers cannot acquire the lock while readers are active; readers see a stable committed view loaded at open.
- Read-only recovery never mutates or repairs the store.
- Concurrent read/write and multi-writer MVCC remain deferred.

## ADR-025 — Bounded recovery resources

**Status:** Implemented.

- Recovery holds at most 4,096 pending operations and 60 MiB of aggregate transaction payload.
- Batch operation count is capped at 4,096; aggregate payload is capped at 60 MiB and further constrained by segment reservation.
- Segment reads are bounded by the 64 MiB segment size.
- Whole-object in-memory APIs remain capped at 1 GiB and will be replaced by streaming APIs in Phase 2.


## ADR-026 — Directory metadata sync is part of the backend contract

**Status:** Implemented on POSIX; Windows capability explicitly unsupported.

- Storage backend exposes directory and parent-directory sync operations alongside file sync.
- Atomic publication and segment creation/rotation must sync namespace metadata before reporting durable success.
- MemoryFault can inject directory-sync failure through the same backend interface used by LogStore.
- If directory sync fails, publication fails and the writer fails closed where the WAL may have advanced.
- Windows currently reports directory sync unsupported. File sync alone is not described as full namespace power-loss durability; the library exposes capability and CLI emits a warning.

## ADR-027 — Validate all catalog reference ingress before commit

**Status:** Implemented, CI unverified.

- Replacement catalogs and snapshot payloads must contain safe unique logical keys and existing digest-verified blobs before WAL append.
- Bound staged catalog size independently of transaction payload size.
- CommitOutcomeUnknown requires reopen before retry; CommittedRecoveryRequired means durable commit succeeded but derived publication failed.
- Enumerated canonical segment inventory is authoritative; only the final segment may be repaired.
- Preserve the current serialized manifest format until a separately tested hash catalog migration is ready.

## Owned hash catalog migration
- Engine now uses Catalog as its in-memory state, with owned keys and fixed-size digest values.
- Transaction preparation clones once per batch; WAL replay mutates the catalog directly.
- Checkpoints and snapshots serialize sorted keys in the existing manifest format; no persistent format bump.
- Serialized metadata capped at 60 MiB; actual heap overhead is higher.
- Full catalog clone and checkpoint serialization remain O(n); no performance claim until benchmarked.
- Code commits a3fc68a, f290430, 6304549. Build and tests UNVERIFIED; P0 exit gate remains open.

## WAL-derived snapshot registry
- Snapshot names and contents are derived exclusively from committed WAL operations; legacy standalone snapshot files are no longer consulted by Engine. Pre-WAL standalone snapshots require explicit migration (not implemented).
- Registry is staged before commit and published without allocation or filesystem I/O after commit. Same-name replacement preserves existing WAL semantics.
- Registry serialized payload budget is 60 MiB; snapshots are full copies for now.
- Checkpoint recovery reconstructs registry from full WAL and applies catalog suffix separately; extra scan cost is intentional until checkpoint format includes registry.
- Verification checks current and snapshot references. Orphan inventory remains pending.
- Regression test covers checkpoint reopen, read-only access and restore. CI UNVERIFIED.

## Checkpoint V2 — combined catalog and snapshot image
- V2 encodes deterministic snapshot registry after the catalog, under the existing image checksum and WAL anchor. V1 remains readable.
- V2 recovery restores both structures and applies committed suffix; invalid image falls back to full replay. WAL prefix still scanned.
- Combined image capped at 60 MiB; larger state falls back to WAL recovery. CI UNVERIFIED. P0 exit gate remains open; P1 not started.


## ADR-028 — Bounded integrity diagnostics and persistence-boundary crash hooks

**Status:** Accepted for P0 implementation; exact-head CI PASS on `d123802c3818dd788dc12f27d62d2459c612b940` (run 48871517429). MemoryFault namespace-model work remains open.

### Decision
- Read-only inventory must continue after detecting a missing or corrupt referenced object and return a bounded structured diagnostic report.
- The verifier recognizes KokoB's known state/object namespaces and Zig File.Atomic's 16-hex temporary basenames. It reports stale temporary files but never removes them.
- Process-crash hooks are compiled only with `-Dcrash-hooks=true`. They expose the actual atomic file publication and segment-rotation boundaries to the Linux SIGSTOP/SIGKILL test harness.
- The crash-hook build may use a reduced segment size to make real rotation deterministic; production builds retain the normal segment limit.
- Multi-operation crash tests must prove all-old or all-new visibility, never a partially applied transaction.

### Consequences
- Inventory can distinguish missing referenced objects from corrupt bytes and unrelated temporary/unexpected entries without mutating the store.
- Diagnostic memory is bounded; when the cap is reached, the report explicitly indicates truncation.
- Process-kill recovery evidence is not power-loss evidence. Platform namespace durability must be evaluated separately.
- Orphan classification is informational and is not permission to delete data.
- Exact-head build/test/CI is required before these additions are considered verified. Run 48871517429 confirms Linux/Windows/macOS build and unit tests plus the Linux expanded crash matrix; this ADR does not close the overall P0 exit gate.


## ADR-029 — Integrity reachability roots and orphan semantics

**Status:** Accepted.

### Decision
- The integrity roots are the current catalog and named snapshots in the committed snapshot registry.
- Historical references appearing only in superseded WAL operations are not reachability roots. WAL remains authoritative for the latest committed state and recovery, but KokoB does not promise arbitrary historical catalog/object restoration from WAL alone.
- A physical object outside current roots is an orphan for inventory purposes.
- Orphan classification is informational. No automatic deletion or garbage collection is authorized by the verifier.

### Consequences
- Verification can report objects no longer reachable from the current catalog/snapshot set without treating historical WAL references as permanent retention roots.
- Garbage collection remains deferred until a separate retention policy, mark phase, sweep safety checks and crash-recovery design are specified.
- Snapshot-only objects remain reachable even when absent from the current catalog.

## ADR-030 — Platform directory metadata durability contract

**Status:** Accepted.

### Decision
- POSIX directory metadata sync is supported on Linux and macOS.
- Windows directory metadata flush is currently unsupported and is explicitly excluded from the supported namespace-durability contract.
- The integrity report exposes `directory_sync_supported`; Windows returns `false`.
- `verify` reports `degraded` (exit code 4) when directory sync is unsupported. File sync is not represented as a guarantee that namespace changes survive power loss.

### Consequences
- The platform limitation is visible to API/CLI callers rather than silently overstated.
- Process-kill recovery tests do not constitute power-loss evidence.
- A future Windows directory-sync implementation can change the capability only after dedicated durability tests.

## ADR-031 — Read-only verification result semantics

**Status:** Accepted.

### Decision
The read-only verifier emits one of five statuses:

| Status | Exit | Meaning |
|---|---:|---|
| `healthy` | 0 | No integrity, recovery or degraded findings |
| `operational_error` | 1 | I/O, permission or operational failure |
| `recovery_required` | 2 | Recoverable torn/incomplete final WAL tail; verifier does not repair |
| `corrupt` | 3 | Authoritative WAL/object corruption, missing reachable data or unexpected namespace entries |
| `degraded` | 4 | Stale atomic temp, invalid derived checkpoint/fallback or unsupported directory sync capability |

### Consequences
- Invalid derived checkpoints are distinguishable from authoritative WAL corruption; WAL replay can recover the catalog.
- Read-only verify never truncates WAL, rewrites checkpoints or deletes temporary files.
- Writable open is the recovery path for supported final-tail recovery.


## ADR-032 — Packed publication and stable identity
**Status:** Implemented; verification pending.
- Logical SHA-256 identity is independent of layout/codec. Existing loose data and WAL stay readable.
- Manifest v2 stores algorithm/config; v1 remains readable. First valid published layout wins. Old clients cannot read new formats.
- KOPS header, KOPK records, KOPE footer (body length and SHA-256). Bounded atomic pack publication, file sync then link then directory sync. Chunks before manifest before WAL. Re-sync publication directories before committing existing packed references.
- Derived index rebuild validates records; no independent authoritative index. Partial range read validates touched chunks, not full blob digest.
- Packed ingestion remains opt-in until regression and performance gates pass. No automatic migration/GC.

## ADR-033 — Optional Zstandard
**Status:** Implemented; distribution pin and tests pending.
- Optional system libzstd via `-Dzstd=true`; raw default. Reference https://facebook.github.io/zstd/doc/api_manual_latest.html.
- Raw records v1; compressed records v2 with codec, logical/stored lengths, CRC-protected header and SHA-256 of logical bytes. Configurable level, threshold and savings; small/incompressible chunks stay raw.
- Decode accepts one exact frame, declared size <= 4 MiB, checks decoded length and digest. Unsupported codec fails explicitly.
- Record linked version in benchmarks; pin/review distributable dependency before release.


## ADR-034 — P2 version state in authoritative WAL
**Status:** Implemented; verification pending.
- Add operation 4 (canonical version event) and 5 (whole version journal import). Use existing WAL reservation, commit and recovery. No independent database for version metadata.
- Clone/stage version projection only for version mutations, validate new content references, publish after durable commit. Full P2 replay on open; existing legacy catalog checkpoints do not encode P2 state. Compare projected maps and journal to independent replay for verify.
- Existing legacy catalog and snapshots are separate, no automatic migration. Old binaries must not open/write stores using P2 WAL; explicit compatibility barrier remains to be reviewed.
- Bound version journal to 32 MiB / 65,536 events; snapshots copy only sorted revision references. Evaluate structural sharing and derived checkpoint after profiling.

## ADR-035 — Version identity, restore and retention
**Status:** Implemented; verification pending.
- Deterministic domain-separated 128-bit IDs; namespace/name and object namespace/key, immutable snapshot name, revision event+ordinal. Store-scoped identity, not random global UUID.
- Linear chronological parent chain, separate mutable visible head. Tombstones retain stable object and history. Snapshot restore moves heads without deleting history; revision restore appends a revision. Full vs selected snapshot semantics explicit.
- Opaque 64 KiB revision/snapshot metadata; same-namespace tags only. Every immutable non-tombstone revision is a retention root. No automatic pruning or deletion.
- Diff is metadata/content identity flags and snapshot membership/change counts, not semantic/text delta.

## ADR-036 — Portable version bundle
**Status:** Implemented; verification pending.
- Export canonical KOVJ v1 event journal with SHA-256 footer and distinct logical blobs named by digest. Publish journal last in empty caller-controlled directory.
- Import validates graph and content IDs and publishes a single WAL operation into an empty P2 graph. Copy content into loose representation independent of source pack/codec. Failure may leave orphan bytes, never partial committed metadata.
- Bundle is not signed, not a whole-store backup, does not merge graphs. Exclusively controlled source and destination required. One WAL transaction size limit applies.


## ADR-037 — Conservative retention and token-gated mark-and-sweep
**Status:** Implemented; verification pending.
- Share one root enumeration between verify and maintenance: legacy heads/snapshots, every immutable non-tombstone P2 revision, explicit global BlobId pins. Pin/unpin use version WAL events; include pins in bundles.
- Separate read-only dry-run from explicit apply. Token covers WAL anchor, mode, path, sorted actions and file fingerprints. Recompute under exclusive lock; reject invalid integrity or active writer. Bound plan to 65,536 actions.
- Sweep canonical unrooted loose objects/manifests only; cleanup recognized atomic temporary files separately. Sync each directory unlink. No automatic pruning of revision history or physical deletion from diagnostics.
- Destructive operations require directory sync support; read-only planning available on Windows.

## ADR-038 — Ordinal-preserving atomic pack compaction
**Status:** Implemented; verification pending.
- Mark every surviving manifest, including unswept orphans. Sync manifest directory/root before freeing unreferenced chunks. Keep canonical first locator of each live chunk in its original ordinal.
- Rewrite sealed replacement via file sync, atomic replace, directory sync. Each prefix is independently safe; invalidates cached locators. Empty sealed pack (48 bytes) preserves contiguous numbering.
- No cross-pack merging or removal of pack files. Legacy full packs unable to fit seal remain unchanged. Evaluate generation-based repack separately. Old readers may reject empty sealed packs.

## ADR-039 — Explicit repair and representation migration
**Status:** Implemented; verification pending.
- Derived checkpoint/image repair replays verified WAL and regenerates both slots, never alters authoritative bytes. Supported final-tail recovery remains existing writable-open semantics.
- Loose repair requires caller-supplied bytes matching expected SHA-256 before and during atomic publication; no guessing or salvage of corrupt packs/manifests/WAL.
- Loose-to-packed migration is explicit and copy-only by default. Optional retire-loose only after destination verification, file and directory durability. Logical identity and WAL references unchanged. Backups and compatible binaries required; no automatic downgrade/migration.


## ADR-040 — Schedulable derived checkpoints and atomic batch
**Status:** Implemented; verification pending.
- Default checkpoint per transaction; configurable transaction/operation thresholds and explicit checkpoint. Always sync WAL before acknowledgment. Failed checkpoint does not undo commit; retry derived image. No implicit close checkpoint.
- One batch is one atomic WAL transaction. Preflight keys/size, publish immutable content first, reuse digest verification only within transaction. Avoid cloning unchanged projections. No independent-transaction group commit.

## ADR-041 — Borrowed immutable event staging and scoped WAL handles
**Status:** Implemented; verification pending.
- Stage version maps and event pointer list; borrow old immutable prefix, own new suffix. Failed stage frees suffix only. Durable commit adopts prefix ownership without allocations. Map copy remains O(history size). Full P2 WAL replay remains required.
- Optional WAL write-handle reuse while exclusive Engine lock held, closes on commit sync/rotation/release. Preserve sync and crash boundaries; off by default. No syscall or allocation benchmark claim.

## ADR-042 — Reader cache and explicit range integrity
**Status:** Implemented; verification pending.
- Separate shared-lock read-only handles; nonblocking lock option; single-thread ownership per handle. Cache opt-in, per reader, <=64 MiB payload / 256 entries, copy results, no write/verify caching.
- Full strict range authenticates all logical bytes and returns requested interval, cache bypass. Touched-chunk range weaker for packed blobs; loose always full. External disk edits while a reader is open unsupported.
- Cache and WAL reuse defaults unchanged until benchmarks and platform tests.

## ADR-043 — SDK candidate and small C ABI
**Status:** Implemented partially; verification pending.
- Public Zig module `kokob`, candidate v0.1 facade, explicit allocator/Io/session/owned-buffer contracts. CLI perf JSON and examples.
- Optional C ABI v1 covers stateless SHA-256 and ID parsing/derivation, caller-owned buffers; no implicit runtime initialization or full store handle ABI. Full C/Rust/Node integration deferred pending stable core and verified SDK.

## ADR-044 — Integrate P1–P4 before concentrated verification
**Status:** Accepted development workflow; integrated implementation UNVERIFIED.
- At user request merge PR #5–#8 with merge commits, retaining ancestry. Integrated source tree matches P4 head exactly. No CI review/build/tests in this merge session.
- Merging is not certification. Keep prior P0 evidence tied to its tested SHA; all P1–P4 gates OPEN. Do not use destructive maintenance on production or publish compatibility/performance claims before verification.
- Code-first follow-ups may add bounded derived codecs, read-only interfaces, validation, counters, adapters and test harnesses; default persistence/recovery behavior and durability must remain unchanged until validated. See [NEXT_WORK.md](NEXT_WORK.md).

## ADR-045 — Isolate version checkpoint experiments from live recovery
**Status:** Implemented; verification pending.
- Explicit KOVC v1 sidecar at state/version-shadow.bin, bounded journal and exact selected checkpoint anchor. Keep existing KOCI v1/v2 unchanged.
- Compare independently replayed prefix to candidate before applying suffix; compare final authoritative state with live projection. A valid checksum does not establish WAL equivalence.
- Never use candidate in default recovery or GC. Missing, invalid or stale candidate cannot alter committed state. Explicit creation may advance legacy anchor before sidecar write. New legacy anchor invalidates prior candidate. Directory sync required for creation.
- Journal checkpoint still reconstructs maps. No speedup claim or new persistent authority; verify crash/compatibility and measure before enabling recovery acceleration.

## ADR-046 — Read SDK, diagnostic tooling and application adapters
**Status:** Implemented scoped baseline, unverified.
- Owned SDK records, scoped deterministic cursors, read-only restore previews; no new authoritative metadata or automatic apply.
- Offline format inspection uses bounded existing decoders; local validation cannot prove global WAL equivalence. No old-writer barrier retrofit claim.
- Session accounting counts completed publication and backend work; no relaxed sync or measured device amplification claim. Prototype layouts/indexes stay outside production.
- Application path manifests remain opaque blobs; retention explicitly through existing roots. ABI additions are stateless and additive. Store handle design is gated by verified Zig runtime/lifecycle. See C_ABI_CONTRACT.md.

## ADR-047 — Current safety boundary and prototype isolation
**Status:** Accepted by product decision on 2026-12-12.

The following choices are the safety boundary for the current implementation phase. They are not permanent architectural limitations:

- WAL remains authoritative for committed state. KOVC/version checkpoint artifacts are opt-in candidates only and are never consumed by default recovery.
- Pack consolidation is read-only planning/estimation. No pack retirement, cross-pack replacement or automatic deletion is enabled.
- Retention is preserve-all. Revision pruning and WAL truncation are not implemented or authorized.
- The C ABI remains stateless identity/hash helpers. A full runtime/store ABI is deferred to `SDK_ROADMAP.md` and requires a separate lifecycle/ownership review.
- Linux crash and persistence-boundary verification is performed on a GitHub Actions Ubuntu runner through manual workflow dispatch; local macOS results cannot be promoted to Linux durability evidence.
- Experimental formats and research codecs remain disabled by default and outside Core persistence/recovery paths.
- Core remains embedded, domain-neutral and Zig-first; application semantics belong in adapters.

Research prototypes may be implemented, tested and benchmarked independently. Prototype results do not authorize production integration, format registration, durability-policy changes or destructive maintenance.

## ADR-048 — SE research and recovery workstream isolation
**Status:** Accepted.

- SE11–SE17 prototypes live under `src/research` or standalone benchmark tooling and must not be imported by the production SDK/Engine unless a later ADR explicitly promotes them.
- Native delta, raw/Zstd/CDC/delta comparisons, persistent metadata reclamation, incremental metadata maps, similarity indexes and dependency graphs must expose bounded inputs, deterministic outputs, authenticated identities where applicable and corruption/limit tests.
- Recovery optimization may reduce derived work only after independent WAL equivalence, fallback behavior and crash evidence; it must not remove WAL scans or weaken sync/checksum ordering by default.
- Linux crash infrastructure is test-only, manual and reproducible. It must report the exact SHA, toolchain, seed and boundary; skipped local runs are not PASS.

## ADR-049 — Conservative recovery suffix selection optimization
**Status:** Accepted and implemented on 2026-12-12.

- `replayAfterCheckpoint` continues to scan every WAL segment and validate sequence/hash-chain integrity before any state is applied. WAL remains authoritative and the normal full replay fallback is unchanged.
- After a scan has completed, suffix selection uses a bounded binary search over the validated in-memory record sequence instead of linearly re-walking the prefix. This changes only derived replay work, not the recovery boundary or committed-state semantics.
- No checkpoint, KOVC artifact, WAL truncation, sync ordering, corruption handling or retention policy is changed by this optimization. Linux crash evidence remains required before further recovery acceleration.
