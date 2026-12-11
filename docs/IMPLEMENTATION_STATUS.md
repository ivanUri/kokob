# KokoB Implementation Status

**Last updated:** 2026-12-12 03:21 Asia/Ho_Chi_Minh  
**Branch:** feature/p0-reliable-local-store-exit-gate  
**Base:** main at b00cb6b01139bb53cdbb060edba5c8bc39feb4f5  
**Toolchain:** Zig 0.17.1  
**CI baseline:** main commit b00cb6b01139bb53cdbb060edba5c8bc39feb4f5 — Linux, Windows and macOS build/unit PASS; Linux cross-process lock/process-kill/crash matrix PASS in run 48866411990.  
**Current feature batch:** exact head `d123802c3818dd788dc12f27d62d2459c612b940` — all three OS build/unit PASS; Linux cross-process lock, process-kill and expanded crash matrix PASS in PR run 48871517429.  
**Purpose:** authoritative implementation handoff. Update this file in every implementation batch.

## Product and architecture invariants
- General-purpose, embedded-first storage engine; payloads are opaque.
- WAL is the authority for committed mutations. Catalog/checkpoint images are derived state.
- One writer per store; multiple shared-lock read-only views. A writer waits until readers close.
- Transactions are Begin → Operation* → Commit. Commit is durable before state is published.
- Bounded resources and deterministic recovery take priority over throughput claims.
- Zig 0.17.1 is the project toolchain.

## Implemented

### WAL and recovery
- [x] Versioned 64-byte record header with bounded payload, CRC32 and SHA-256 previous-record chain.
- [x] Multi-segment WAL with monotonically numbered segments, global sequence and footer-linked digest chain.
- [x] Transaction reservation accounts for operation count, per-operation framing, payload bytes, commit frame and footer reserve.
- [x] LogStore.commitBatch commits 1–4,096 operations in one WAL transaction; aggregate payload is bounded by the segment budget.
- [x] Engine.transact supports replace-state, put-reference and snapshot mutations.
- [x] Engine validates and stages the next catalog before commit; after durable Commit, one state-pointer swap publishes the whole catalog generation.
- [x] Writer is poisoned after partial write/sync failure; caller must close and reopen.
- [x] Recovery validates transaction ID, operation count and SHA-256 operation digest before applying.
- [x] Torn/incomplete final transaction is removed by writable recovery. Read-only recovery fails closed instead of modifying files.
- [x] Full integrity scan validates every segment, global chain, transaction digest and each catalog-referenced object.

### Checkpoint and publication
- [x] Alternating CRC-protected WAL checkpoint slots.
- [x] Versioned CRC-protected catalog checkpoint image bound to generation, sequence, transaction/operation counts and WAL digest.
- [x] Valid image restores catalog and applies only the committed suffix; prefix bytes are still scanned for global chain validation.
- [x] Missing/corrupt/stale image falls back to full WAL replay.
- [x] Atomic publication for blobs, snapshots, checkpoint slots and catalog images.
- [x] Parent-directory fsync on Linux, macOS and FreeBSD after directory-entry changes.
- [x] POSIX directory-sync failures are surfaced; unsupported platform capability is explicitly distinguished.

### Concurrency
- [x] Exclusive writer lock.
- [x] Shared read locks and Engine.openReadOnly.
- [x] Multiple read-only Engine instances can coexist.
- [x] Read-only Engine rejects put, snapshot, restore and transaction mutations.
- [x] Lock test proves two shared readers coexist and a nonblocking writer cannot acquire an exclusive lock until readers release.
- [ ] Dedicated cross-process lock contention integration test. Current lock test exercises OS file locks from separate file handles within one test process.

### Fault tests and resource bounds
- [x] Deterministic MemoryFault backend runs the actual LogStore code.
- [x] Short-write, write-failure, sync-failure and crash/reopen tests.
- [x] Exhaustive representative transaction byte-cut matrix: 289 byte cut positions.
- [x] Seeded deterministic write-cut matrix: 64 seeds.
- [x] Bit-flip detection matrix: 32 seeds.
- [x] Record reordering rejection.
- [x] Truncated commit tail is discarded and never replayed as committed.
- [x] Corrupt catalog checkpoint image falls back to authoritative WAL replay.
- [x] Directory-sync failures are injected through the Storage Backend interface; failed atomic publication preserves the previous durable image in MemoryFault.
- [x] Directory-sync failure during segment creation/rotation fails closed and poisons a partially rotated writer.
- [x] Recovery pending transaction bound: 4,096 operations / 60 MiB payload.
- [x] Batch bound: 4,096 operations / aggregate payload capped at 60 MiB and segment reservation.
- [x] Segment reads are capped at 64 MiB; individual object reads remain capped at 1 GiB.

### Process crash and CI
- [x] Linux process-kill integration interrupts a real CLI object-ingestion process, reopens the store, verifies integrity and checks committed-object visibility.
- [x] Linux CI build, unit tests and process-kill test passed on commit 2acfb8c015db9d0effbbde80b438dbc0f98bf264.
- [ ] Process-kill at every WAL write, Commit sync, checkpoint publication and directory-sync boundary.
- [x] Latest Linux build, unit, cross-process lock and process-kill jobs pass.
- [x] Latest Windows build and unit tests pass.
- [ ] Latest macOS job is still queued; require a green result before merge.

## Explicit limitations — do not claim Phase 1 fully closed yet
1. Windows directory metadata flush is not implemented. Windows file sync is available, but namespace durability after create/rename is not claimed. The backend currently treats DirectorySyncUnsupported as an explicit platform limitation so ordinary use can continue.
2. macOS and Windows matrix jobs have been added but are not yet verified green. Linux process-kill is the only real process-crash CI path.
3. The process-kill script interrupts object ingestion; WAL byte-cut and corruption behavior is tested through the same LogStore implementation against MemoryFault, not yet by killing a child at every filesystem durability boundary.
4. Cross-process lock contention is not yet tested end-to-end. The current lock test uses multiple OS file handles in one process.
5. Incremental recovery skips prefix transaction application but still reads/scans the WAL prefix to validate the global sequence/hash chain.
6. Engine.putFile and getFile still materialize whole objects in memory (read limit 1 GiB). Streaming reader/writer belongs to Phase 2 and is not yet implemented.
7. The in-memory catalog is still a text manifest representation. A dedicated rebuildable index is a later content/index phase.
8. Snapshot files are derived from WAL operations and atomically published; crash injection at every snapshot publication boundary remains to be added.

## Remaining Phase 1 work — ordered
1. Wait for and fix the latest Linux/macOS/Windows CI matrix and cross-process lock job.
2. Add child-process crash tests around WAL append, Commit sync, checkpoint slot/image publication and directory sync.
4. Decide and document the Windows durability contract; implement a real directory metadata flush if the platform supports a reliable primitive, otherwise expose the limitation through a public capability/status API and CLI warning.
5. Add seeded fault schedules for sync failures, checkpoint publication and directory metadata failures.
6. Reconcile this status and roadmap after all tests pass; only then mark Phase 1 complete.

## Deferred to Phase 2
- Streaming reader/writer and bounded I/O buffers for 1 GiB objects.
- Fixed-size vs FastCDC benchmark.
- Chunk storage and append-only pack files.
- Rebuildable content index, compression and cross-revision deduplication.

## Handoff protocol
1. Read this file and docs/ROADMAP.md.
2. Inspect latest main SHA, open PR head and current CI before changing persistence code.
3. Read docs/ARCHITECTURE.md and docs/ADRS.md before changing formats or durability order.
4. Do not mark a task complete because code exists; require behavior tests and green CI.
5. Preserve explicit limitations; never claim Windows power-loss durability without a verified directory metadata flush.

## Architecture correctness batch — 2026-12-12
- Commits 0ca239fa6ffcb58ea7b1d0c8b2d2006c0b2c1003 and 29869e7d406547f017da4da72bdbbe0c0edcdc15 validate replacement/snapshot references and make segment enumeration authoritative.
- Regression coverage rejects malformed replacement/snapshot and missing blob references before commit.
- CI for this batch: UNVERIFIED. P0 remains open.
- Hash catalog migration, snapshot authority/replay consistency, full integrity inventory, and boundary crash tests remain open.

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

## Main correctness batch — 2026-12-12
- 1bf97467625237adb58af6ca541d6fad8d59366c: single ownership transfer during Engine.open, canonical catalog validation, early poisoned transaction rejection, digest verification before export.
- 17cb3a58014bf9d9a6b947ef82fd6ef44477544e: registry framing included in serialized budget; roundtrip/replacement/truncation test.
- 4b5919b48f3d38c737c9881f306d754ea375f671: nonempty batch atomicity and snapshot replacement/reopen regression test.
- Baseline merge 923b6de CI run 48860301460 succeeded. New code tests UNVERIFIED until exact head CI completes; no local build performed.
- Next: verify new CI, then A2 segment recovery and A3 checkpoint anchor correctness. P0 remains open, P1 gated.

## Recovery hardening follow-up
- 74d3bd51f6aef970925ebc7c7aff06565905b7f6: reject repair of sealed segment tails, sync incomplete transaction truncation, validate checkpoint slot parity and commit/footer boundaries, reject nonzero counters on empty anchor, try older valid slot.
- 723cfab9e7b02fc58955af0d47dbbaef48c49658: regression test for invalid newest checkpoint fallback.
- Tests added, new CI unverified; no local build. A2/A3 remain open pending tests and full anchor transaction validation. Next: verify CI, audit blob durability, integrity inventory and deterministic crash boundaries. P0 not certified; P1 gated.

## P0 durability and inventory follow-up
- 0834b9b: enforce object size and sync existing duplicate file before publication returns.
- 9745c73: CLI verify/list/get use shared read-only engine; register catalog and registry tests.
- e7d0c7d: bounded reachability inventory, physical digest verification and orphan counts; regression test for snapshot-only roots.
- 71477b7: CLI inventory report.
- Process crash script now requires killed child and explicitly reopens writer before read-only verification. Timing-based test still not deterministic; temp file classification and persistence boundary failpoints remain pending.
- Inventory fails fast on corruption/unexpected entries; historical reachability, forensic diagnostics, checkpoint equivalence and symlink race hardening remain pending. No deletion authorization.
- CI and local build UNVERIFIED. P0 exit gate open, P1 not started.

## Independent WAL verification
- e1ee41d08cbf57d4c2385e163aeaa1ffcf9c7665: replay into independent catalog and snapshot registry, compare canonical encodings, regression test for catalog divergence.
- Legacy stores without committed WAL are excluded from equivalence check. Full replay adds bounded metadata allocations and scan cost.
- CI runs through 48862533460 had no conclusion at inspection. New test unverified; no local build. Remaining: deterministic persistence-boundary process kills, backend namespace fault model, stale temporary classification, exact-head CI and platform durability evidence. P0 remains open.

## P0 final hardening batch (implementation, not certification)
- 3c1caa4: MemoryFault rename/truncate failures and explicit durable directory-entry loss; regression test.
- 7a26cdd / 58a71e9: opt-in Linux crash hooks, disabled by default.
- a59c1f4 / ceef324 / 79ef12d: actual blob, WAL, catalog and checkpoint persistence markers.
- 8334574 / 8544af9: 12-boundary SIGSTOP/SIGKILL recovery matrix and Linux CI integration.
- b64173b / 6629310: inventory diagnostics for .atomic-tmp, corrupt physical blobs and unexpected entries; CLI nonzero on corruption.
- Remaining: verify exact-head CI/build; rotation and checkpoint internal boundaries, multi-operation crash cases, real atomic temp naming, referenced corruption diagnostics, historical reachability and complete namespace fault model. Windows directory sync unsupported. No power-loss guarantee from process kill. P0 exit gate remains OPEN, P1 gated.

## P1 started by explicit user exception
P0 exit gate remains OPEN; user will run tests later. P1.1 partial: 81b9dc8 bounded 64 KiB transfer, two-pass file hashing/copy with source change detection, atomic verified export, existing SHA256 format and crash hooks preserved. Engine file APIs routed through transfer. No build/test verification. 1 GiB cap retained; seekable sources only, general streaming writer/cancellation and tests pending. Next: streaming regression tests, fixed-size chunker then CDC research. Do not mark P0 or P1 PASS.

## P1 content primitives follow-up
- 443650d: incremental fixed-size and Gear CDC chunker, bounded min/avg/max, deterministic tests. Gear v1 is not FastCDC; benchmark and normalized FastCDC evaluation pending.
- a30194a: KOBM v1 ordered chunk manifest codec, SHA256 logical digest, per-chunk digest/length, CRC32, bounded entries and size, corruption test.
- Registered tests in main. No build or CI verification performed. These primitives are not yet connected to Engine persistence; existing loose blob format unchanged.
- Next: durable chunk store and manifest publication, reconstruction and verifier integration; then pack format/index, compression, metrics and benchmarks. P1 remains incomplete; P0 exit gate open by user exception.

## P1.4–P1.6 implementation batch
- 443570d: KOPK v1 chunk record framing with length, SHA-256, header CRC and torn/corrupt detection.
- 42a681f: rebuildable in-memory content index scanning pack records; duplicate chunk identity retains first locator.
- 12632fb (chunk store module commit from prior step): durable immutable one-record-per-pack publication, startup index rebuild, digest lookup and readback. This is NOT yet multi-record append-only pack rotation/sealing.
- 373d26d: ContentStore composes chunker + chunk store + KOBM manifest; chunk-level dedup across blobs; reconstruct and verify whole blob SHA-256. Manifests atomically published separately.
- 8c...: tests registered in main (see actual commit).
- Limitations: no Engine/catalog integration; pack granularity currently one chunk per immutable pack (not packed multi-record append-only); no pack footer/sealing/compaction; index rebuilt in memory, not persisted; no streaming chunk-to-pack writer (put takes []const u8); P1.7 compression absent. No build/test/CI verification. P0 exit gate remains open. Next: fix CI/compiler issues first, then true multi-record append-only pack with footer and bounded rotation, Engine content-object API integration and streaming ingest.


## Current execution — P0 integrity and persistence-boundary batch (2026-12-12)

**Branch:** `feature/p0-reliable-local-store-exit-gate`  
**Base:** `b00cb6b01139bb53cdbb060edba5c8bc39feb4f5`  
**Implementation commits:**
- `9565da2283a5c8539d99d4c4a82f256fe8173863` — read-only integrity inventory reports missing/corrupt reachable blobs rather than aborting; adds bounded diagnostics, state/segment inventory checks and regression tests.
- `9cc89a5550fba2f72fc9117e09d09f041e4bf7ef` — crash hooks around atomic checkpoint/catalog temporary write, file sync, rename and directory sync; segment namespace create/sync boundaries.
- `235fc7343f644ca58fcc3d3483972d2881f4fa6e` — segment footer write/sync failpoints during rotation.
- `c2e34f1d9ad4b02040b9bd6d3ba4b27b0ccd3b1a` — CLI prints bounded integrity diagnostics and fails on missing/corrupt references.
- `46e499ff685e882cf37f3634816f1cdf226159be` — process-kill matrix expanded for checkpoint internals, multi-operation atomicity and actual segment rotation.
- `b5b734651c62ad4112bfb392923e4d0f00d7f8ba` — include the legacy working manifest in the known state inventory.
- `48d2abdf85eac9a44b1736c136ba8df544218afe` — qualify diagnostic enum references in regression tests.
- `e9ff9de3311f7cc742c0bfd8accb6ddebeaa860f` — initial PR head; CI exposed invalid Zig array-repeat whitespace syntax.
- `d123802c3818dd788dc12f27d62d2459c612b940` — replace array initialization with `@splat`/undefined bounded storage; exact-head CI PASS.

**Implemented, not yet certified:**
- Inventory reports missing referenced objects, corrupt referenced objects, stale temporary files and unexpected entries with a fixed 128-entry diagnostic cap.
- Verifier recognizes Zig File.Atomic's 16-hex temporary basenames in known state/object directories. Temporary files are reported, never deleted.
- Crash hooks cover checkpoint and catalog image temporary-write/sync/rename/directory-sync, plus segment footer write/sync and new segment create/directory-sync. Hooks remain disabled unless `-Dcrash-hooks=true`.
- Crash-hook build uses a 4 KiB segment budget only for deterministic rotation tests; normal builds retain 64 MiB.
- Test-only `crash-batch` command exercises two-reference commits without adding a production CLI command.
- Process-kill tests now assert all-old/all-new for two-operation transactions and that a rotation-triggering candidate is not exposed.

**Verification:**
- Exact feature-head build: PASS on Ubuntu, Windows and macOS.
- Exact feature-head unit tests: PASS on Ubuntu, Windows and macOS.
- Linux cross-process writer lock: PASS.
- Linux process-kill recovery: PASS.
- Expanded Linux persistence-boundary crash matrix: PASS, including checkpoint temp write/sync/rename/directory sync, image temp write/sync/rename/directory sync, multi-operation all-old/all-new, and segment footer/create/directory-sync boundaries.
- Exact-head PR run: [48871517429](https://github.com/ivanUri/kokob/actions/runs/48871517429), head `d123802c3818dd788dc12f27d62d2459c612b940`.
- Local build was unavailable in the execution container; CI is the verified build/test source.

**Known remaining P0 work:**
- Complete MemoryFault's separate durable-file-byte and durable-directory-entry model, including deterministic operation-index/fault-kind schedules and both possible outcomes around failed namespace sync.
- Exact-head CI and the expanded Linux process-kill matrix are green; keep them as regression gates on subsequent commits.
- Windows directory metadata sync remains unsupported and is explicitly not a power-loss durability claim.
- Decide/document historical WAL reference retention for inventory; orphan classification is not deletion authorization.
- Re-run full P0 exit-gate review only after all exact-head tests are green. P0 remains OPEN; P1 remains gated.
