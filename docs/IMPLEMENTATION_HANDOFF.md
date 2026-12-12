# KokoB — Implementation Handoff / Execution Plan

Date: 2026-12-12
Baseline merge: 721e915f292239c613f94d1a97407a1e20f8b227
Repository: https://github.com/ivanUri/kokob
Toolchain: Zig 0.17.1 (verify build.zig.zon and CI before work).
Status: P0 historically verified; P1–P4 merged into main, integrated build and exit gates UNVERIFIED; P4 partial.

> **Current integration baseline (2026-12-12):** P0–P4 are merged into main. P0 passed on its earlier verified revision; no build, tests, CI review or benchmark was performed on the integrated P1–P4 tree. Historical batch notes below describe their status at the time, not the current branch state. Use [NEXT_WORK.md](NEXT_WORK.md) for the current execution order.

## 1. Resume instructions for Codex or any engineering agent
Act as Principal Systems Engineer. Implement production code, behavior tests, documentation, commit and push. Do not stop at interfaces or plans. Read this file, IMPLEMENTATION_STATUS.md, ARCHITECTURE.md, ADRS.md, ROADMAP.md, README, build files and all relevant source/tests. Discover research files if present; do not assume they exist. Verify actual implementation against this handoff; source and reproducible tests take precedence over historical claims.
Run git status --short, git fetch --all --prune, git branch -avv, git log --oneline -20, git branch --no-merged origin/main. Preserve user changes. Start new work from latest main; never force push. Current user instruction is code-first: implement narrowly scoped NEXT_WORK tasks, add tests but defer running builds/tests/CI/benchmarks until explicitly requested. Before any production use or exit-gate claim, run zig version, zig build, zig build test, inspect CI and execute integration scripts, recording exact SHA, OS/filesystem and outcomes. Never disable tests or report queued CI as PASS. Do not activate unverified recovery/format/destructive changes by default.
Product: embedded versioned storage engine for large incrementally changing data. Core understands bytes, identities, logical objects, revisions, snapshots, transactions, metadata. Not SQL/vector/AI-specific/distributed/filesystem replacement. Correctness > durability > simplicity > bounded resources > maintainability > performance.

## 2. Existing implementation map (verify against source)
- src/engine.zig: Engine, single writer/shared readers, batch mutations, staged catalog and registry, WAL commit, checkpoint publication, legacy manifest migration.
- src/storage/catalog.zig: owned StringHashMap of logical key to 64-byte hex SHA256; sorted manifest serialization; 60 MiB serialized cap; clone per transaction.
- src/storage/snapshot_registry.zig: WAL-derived snapshots, owned full manifest copies, 60 MiB payload budget, deterministic length-prefixed encoding.
- src/storage/checkpoint_image.zig: KOCI v2, 80-byte header, catalog length, registry suffix, CRC32, generation, sequence, counters, digest. V1 reader retained. Combined image max 60 MiB; oversized image falls back to WAL.
- src/storage/log_store.zig: segmented WAL, sequence/hash chain, reservation, recovery, alternating checkpoint slots, replay suffix; prefix still scanned.
- src/storage/segment.zig, recovery.zig, core/format.zig: framing, checksums, footer, transaction validation.
- src/storage/backend.zig: filesystem and MemoryFault, shared/exclusive lock, seeded writes, atomic write, directory sync and segment enumeration.
- src/storage/object_store.zig: SHA256 sharded blobs, atomic no-clobber publication, bounded verification; putFile still reads whole input.
- src/storage/durability.zig: POSIX directory sync; Windows unsupported capability.
- scripts/test-process-crash.sh, scripts/test-cross-process-lock.sh and .github/workflows/ci.yml: existing integration coverage; inspect actual assertions.
- Legacy manifest/snapshot_store modules may remain; remove unused paths only after compatibility decision and tests.

## 3. P0 remaining work — ordered execution batches

### Batch A: baseline and recovery correctness (blocking)
[ ] A1. Run all builds/tests on exact main SHA; inspect Linux/macOS/Windows CI jobs and logs. Fix Zig API/type errors, unused declarations, error-path ownership and test regressions from recent catalog/registry migrations. Review every allocation transfer and errdefer; use testing allocator and failure injection where available.
[ ] A2. Review segment inventory and recovery: canonical segment names, no gaps including distant gaps, duplicate identity, reject unexpected segment after unsealed segment, validate footer, sequence and previous digest. Never truncate sealed or non-final segments. Validate transaction boundaries and distinguish incomplete final tail from corruption. Check empty store creation, final sealed segment rotation, empty segment chain, missing file between enumerate and read. Ensure current_path ownership and lock release on all failures. Add tests for each.
[ ] A3. Review checkpoint anchor validation: require valid commit boundary or explicitly valid empty anchor; counters and digest must match actual WAL. Handle footer anchors explicitly. Reject stale/mismatched image, corrupted registry, unsupported version, invalid lengths, duplicate keys, oversized image. Select valid alternating slot or fall back to full replay. Verify V1 compatibility and V2 suffix replay across rotation. Check that checkpoint failure never changes acknowledged transaction outcome. Compare canonical recovered state against independent full WAL replay in tests. CRC detects accidental corruption, not malicious rewriting; do not claim cryptographic authentication of catalog.
[ ] A4. Ensure snapshot restore/list/verify only consult authoritative registry, not legacy files. Decide migration of pre-WAL snapshots explicitly: fail with migration-required or import under controlled transaction; never silently lose data. Test same-name replacement, empty snapshot, snapshot-only blob, read-only reopen, corrupt checkpoint fallback, multiple snapshots across segments.
[ ] A5. Audit commit outcomes: before commit record failure must not expose state; uncertain write/sync poisons writer and requires reopen; after successful sync publish prepared catalog/registry without allocation or fallible I/O. Derived checkpoint errors must not report transaction aborted. Document caller retry contract and transaction identity. Validate raw replace_state/snapshot and put_reference ingress. Ensure aggregate metadata and batch limits are enforced before WAL writes. Add nonempty multi-key batch test with invalid last operation, allocation failures, crash/reopen.
Acceptance: exact state equivalence, no silent corruption, no leaked allocations, no known correctness bug.

### Batch B: blob durability and backend contract
[ ] B1. Audit object_store atomic temp -> bounded write -> file sync -> no-clobber link -> shard directory sync -> parent/root sync for new directory entries. Existing digest must be verified and durability re-established if prior publication failed. Handle concurrent same-digest publication, partial legacy final file, stale temp and failed directory sync. Never overwrite corrupt immutable content silently. Separate orphan from committed content. Test zero length, large object, duplicate, corrupt existing blob, concurrent publishers and failed sync.
[ ] B2. Backend operations: create/read/write/short-write/file sync/directory sync/atomic publish/rename/truncate/enumerate/remove/lock/unlock. Specify which operations may partially succeed and what becomes durable. No hidden create on WAL append. Review recursive root creation and ancestor directory fsync. Windows: expose explicit weaker namespace durability capability, do not claim equivalent power-loss guarantee; investigate supported APIs and document evidence. Linux/macOS test actual filesystem operations.
[ ] B3. Extend MemoryFault to model volatile file bytes and directory entries separately, durable bytes and durable namespace, atomic rename/link outcomes, crash restoration, cleanup. Fault schedule keyed by seed + operation index + fault kind; reproducible diagnostics. Cover create, write/short write, partial write, file sync, directory sync, rename/link, truncate, remove, lost entry, torn record/checkpoint, bitflip, missing segment. Model both possible outcomes after failed sync/rename where applicable. Do not model only the convenient outcome.
Acceptance: no committed reference to missing/corrupt blob in tested supported durability scenarios.

### Batch C: full read-only integrity verification
[ ] C1. Add structured IntegrityReport (counts and bounded diagnostics) and read-only verification path. Validate WAL framing/chain/transactions, checkpoint slots/anchors/images, catalog equivalence to WAL, snapshot registry, current and snapshot references, historical WAL references if retained as reachable by policy. Revision references when implemented. Distinguish invalid derived checkpoint (recoverable) from authoritative WAL corruption.
[ ] C2. Enumerate objects/ shards and canonical digest filenames. Reject malformed names/shards or unexpected file types without following symlinks. Verify file digest with bounded buffer. Build reachable digest set from authoritative state and documented historical retention policy. Report missing, corrupt, unreferenced/orphan, stale temporary, unexpected entries separately. Orphan is not automatically corruption or safe-to-delete. Bound memory/diagnostic count; return explicit resource limit if exceeded.
[ ] C3. CLI verify must not repair/truncate/create store files; use read-only open or dedicated forensic scanner. Report incomplete final transaction separately; no automatic deletion. Machine-readable output and exit status: healthy, corruption, recovery required, operational error. Keep existing API compatibility or document breaking change.
[ ] C4. Tests: healthy store, missing current blob, missing snapshot-only blob, corrupt referenced/unreferenced blob, orphan, invalid shard, missing segment, corrupt checkpoint with valid WAL, torn tail, verify does not modify filesystem. Test current/snapshot shared digest counted once in physical inventory.
Acceptance: verifier identifies all injected corruption without modifying store.

### Batch D: deterministic process-level crash tests
[ ] D1. Add test-only failpoint hooks in actual persistence path; production builds must not enable arbitrary crash hooks. Child emits boundary marker and blocks; parent waits with timeout then kills child, verifies signal exit (not normal exit). Avoid relying solely on sleep/timeout races.
[ ] D2. Matrix: before/after temp write, blob file sync, atomic publish, shard/root directory sync, WAL begin, operation, commit record write, commit sync, in-memory publication, segment footer sync/new segment creation, checkpoint slot publish, image publish. Reopen using real engine; assert old state or new state according to boundary. Before durable commit no acknowledged mutation; after durable commit new state required under process-kill model. Between write and sync outcome may be old/new but never partial batch. Validate all referenced bytes and snapshots.
[ ] D3. Cross-process locks: exclusive writer vs writer, writer vs readers, multiple readers, release on kill, no accidental store mutation from reader. Test supported OS; document platform skips. Run deterministic seed matrix in CI with failing seed printed.
Acceptance: process-kill tests prove process recovery only, not power-loss durability. Power-loss claims require separate storage model/platform evidence.

### Batch E: P0 exit gate
[ ] E1. Review all P0.1–P0.9 requirements against code and tests. Public batch transaction API currently transact(slice); add explicit begin/put/commit/abort builder if needed, with bounded reservation and ownership. Delete deferred until semantics specified.
[ ] E2. Build + unit + integration + fault + crash/reopen + cross-process locks pass at exact head SHA. Linux/macOS/Windows results recorded; unsupported durability capabilities explicit. No known P0 correctness bug.
[ ] E3. Update README, ROADMAP, ADRS, IMPLEMENTATION_STATUS and this handoff. Record commands, seed, CI links, commit SHA, remaining platform limitations. Merge only with checks passing or explicit user exception; exception does not pass exit gate.
Do not start P1 until E1–E3 verified.

## 4. P1 Content Engine — implementation sequence after P0
### P1.1 Streaming
[ ] Introduce reader/writer API with explicit ownership, finish/abort, cancellation and bounded buffers. Incremental SHA256. Stream input to temporary file, sync, publish only after digest known; no whole-object allocation. Stream restore and verify digest; output publication policy explicit. Keep small-object convenience wrappers over same implementation. Tests 0 bytes, boundary sizes, short read/write, cancellation, failure cleanup, large object under RSS budget. Benchmark peak RSS vs size.
### P1.2 Chunker
[ ] Research fixed-size vs FastCDC; define pure incremental interface independent of storage, deterministic output across input buffer boundaries. Version algorithm/config, min/avg/max constraints, fixed-size baseline, CDC implementation after research. Test golden vectors, empty input, repetitive/random data, insertion/deletion stability, max bound, split-buffer equivalence. Benchmark before default selection.
### P1.3 Identity
[ ] Typed ObjectID, RevisionID, BlobID, ChunkID, PackID/physical locator; review core/ids.zig. Keep SHA256 compatibility unless measured BLAKE3 benefit and migration ADR. Domain separation/versioning where needed; hash uncompressed logical bytes. No physical offset in logical identity.
### P1.4 Chunk storage
[ ] Immutable chunk records and ordered blob manifest with version, logical size, chunk IDs and lengths. Validate length sums/overflow, digest and ordering. Commit blob reference only after all chunks and manifest durable. Reconstruct streaming; partial reads when safe. Test exact reconstruction, cross-object/version dedup, missing/corrupt chunk, crash before publication.
### P1.5 Pack storage
[ ] Research pack format and choose append-only framing with header/version, chunk ID, logical/stored lengths, codec, checksum, footer/seal. Bound record size; safe rotation and torn-tail recovery. Pack durability before WAL references. Index derived from records, no parallel authoritative mapping. Tests rollover, sealed corruption, incomplete tail, duplicate chunks, crash/reopen.
### P1.6 Content index
[ ] Content ID -> pack ID, offset, stored/logical length, codec. Rebuild from authoritative pack records; validate bounds and duplicates. Checkpoint optional derived index with version and anchor. Test rebuild equivalence, corrupt index fallback, missing pack, stale locator.
### P1.7 Compression
[ ] Evaluate Zstandard dependency, license, pinned upstream and Zig wrapper. Per-chunk configurable compression, threshold, skip incompressible, bounded decompression, exact length/digest verification. Codec ID and version compatibility. Test invalid codec, malformed compressed data, decompression bomb limits, mixed codec packs. No unnecessary dependency.
### P1.8 Metrics and exit
[ ] Logical/physical bytes, unique/reused chunks, dedup ratio separately from compression ratio, metadata overhead, pack utilization, throughput. Benchmark fixed vs CDC, pack vs loose files, compression levels. Exit: bounded RSS for large objects, deterministic chunking, exact reconstruction, dedup across objects/versions, pack recovery, index rebuild, corruption detection and reproducible results.

## 5. P2–P4 subsequent roadmap
P2: namespace, stable logical identity, immutable revision with parent, opaque metadata, snapshots/tags/history/compare/restore/export/import. Evaluate structural sharing before copying entire catalog. No branching/merge/distribution required. Test snapshot consistency and historical reachability.
P3: read-only verifier, explicit repair, mark-and-sweep GC, orphan cleanup, compaction, migration. Roots include current state, revisions, snapshots, tags, active transactions and pins. Never delete solely because absent from working catalog. Crash-safe compaction publishes new locations before retiring old packs. Dry-run and recovery tests mandatory.
P4: batch commit, checkpoint scheduling, read concurrency, bounded cache, range reads, allocation/syscall reduction, write/read amplification, stable Zig API, CLI JSON, examples, optional C ABI. Do not remove sync/checksum without explicit durability mode.

## 6. Benchmark protocol
Record hardware, OS, filesystem, Zig version, build mode, dataset generator seed, configuration and commit SHA. Datasets: small objects, large objects, random incompressible, repeated content, incrementally edited versions. Measure ingest/read/restore throughput, P50/P95/P99 latency, peak RSS, dedup/compression ratios separately, startup/recovery, index size, metadata overhead, write/read amplification, GC duration when implemented. Report cold/warm cache separately and sync mode. Do not compare competitors on unequal workloads.

## 7. Architecture decisions and research
Use TigerBeetle principles: authoritative log, deterministic recovery, checksums, bounded resources, fault simulation, serialized commits. Do not copy its financial record model or replication protocol. Research upstream Zig std I/O and OS durability contracts before platform changes. Evaluate existing libraries (FastCDC, Zstd, hashing) with license, version, maintenance and benchmarks. Prefer small wrappers; no dependency types in public API. No LSM/B+Tree/MVCC until workload evidence warrants. Preserve format versioning and migration paths.

## 8. Session handoff discipline
After every meaningful batch update this file and IMPLEMENTATION_STATUS.md with completed task IDs, exact commits, branch, PR, tests/CI links, invariants verified, known bugs, decisions and next task. Mark only verified tests PASS; use UNVERIFIED otherwise. Keep checklist unchecked for partial work. Never rely on chat history as the only source of implementation state. If context runs low, commit safe changes and write exact next action and reproduction command before ending.
Next action: Batch A1 — fetch main, inspect latest CI, run build/tests and fix regressions. Then A2–E in order. P1 remains gated.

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


## P0 integrity and persistence-boundary execution — 2026-12-12

**Execution branch:** `feature/p0-reliable-local-store-exit-gate`  
**Base main SHA:** `b00cb6b01139bb53cdbb060edba5c8bc39feb4f5`

This batch does not close P0 and does not authorize starting more P1 work.

### Code changes
- `9565da2283a5c8539d99d4c4a82f256fe8173863`: `verifyInventory` now verifies authoritative WAL/replay first, then reports missing/corrupt reachable blobs without aborting inventory. Added fixed-size bounded diagnostics and regression tests. Scans known state and segment namespaces; reports stale temporary and unexpected entries.
- `9cc89a5550fba2f72fc9117e09d09f041e4bf7ef`: test-only failpoints inside actual filesystem atomic publication: temp write, temp file sync, rename and parent-directory sync for checkpoint slots and catalog images; segment create and directory-sync boundaries.
- `235fc7343f644ca58fcc3d3483972d2881f4fa6e`: failpoints after segment footer write and footer sync.
- `c2e34f1d9ad4b02040b9bd6d3ba4b27b0ccd3b1a`: CLI verify emits diagnostic kind/path and exits nonzero for missing/corrupt references.
- `46e499ff685e882cf37f3634816f1cdf226159be`: expanded SIGSTOP/SIGKILL matrix for checkpoint internals, two-operation commit atomicity and segment rotation.
- `b5b734651c62ad4112bfb392923e4d0f00d7f8ba`, `48d2abdf85eac9a44b1736c136ba8df544218afe`: state inventory compatibility and test type corrections.

### Important implementation details
- Zig `File.Atomic` fallback uses a 16-character lowercase hexadecimal temporary basename in the destination directory. Inventory recognizes that pattern only inside known KokoB state/object directories; it reports but never deletes temporary files.
- The 4 KiB segment budget is compile-time restricted to `-Dcrash-hooks=true`; production builds continue to use the 64 MiB segment limit.
- The hidden `crash-batch` command is compiled only in crash-hook builds and is not part of the normal CLI surface.
- A process-kill test demonstrates process recovery, not power-loss durability. No power-loss claim is added.

### Verification status
- Initial PR head `e9ff9de3311f7cc742c0bfd8accb6ddebeaa860f` failed build because Zig 0.17.1 rejected the array-repeat initializer whitespace; corrected in `d123802c3818dd788dc12f27d62d2459c612b940` using `@splat`/undefined bounded storage.
- Exact feature-head Actions run [48871517429](https://github.com/ivanUri/kokob/actions/runs/48871517429), head `d123802c3818dd788dc12f27d62d2459c612b940`: Ubuntu build/unit PASS; cross-process lock PASS; process-kill recovery PASS; expanded persistence-boundary crash matrix PASS. Windows build/unit PASS. macOS build/unit PASS.
- Main baseline run [48866411990](https://github.com/ivanUri/kokob/actions/runs/48866411990): Linux, Windows and macOS build/unit PASS; Linux lock/crash matrix PASS.
- Local build was not possible in the execution environment; exact-head GitHub Actions is the verification source.

### Branch review
- `feature/p0-recovery-hardening`: 0 commits ahead, 50 behind main; no unique commits to merge.
- `feature/p0-durable-engine-integration`: 36 ahead and 152 behind, diverged.
- `feature/p0-durable-storage-engine`: 9 ahead and 154 behind, diverged.
- Do not merge the two diverged historical branches wholesale. Main already contains the merged implementation line; cherry-pick only after a separate source-level review proves a missing fix.

### Next work — still P0
1. Exact-head CI is green. Keep the expanded matrix enabled and rerun it on every follow-up P0 commit.
2. Complete MemoryFault's independent durable-byte/durable-directory-entry model. Add deterministic fault scheduling keyed by seed, operation index and fault kind; model both possible outcomes after failed rename/directory sync, plus truncate/remove/lost-entry behavior.
3. Review historical WAL references and explicitly document the orphan reachability policy. Orphans must never imply automatic deletion.
4. Review diagnostics and temporary-file inventory on all three platforms; Windows namespace sync remains explicitly unsupported.
5. Re-run the complete P0 exit gate (A–E) after the MemoryFault batch. Update this file, IMPLEMENTATION_STATUS, ROADMAP, ADRS and README only with verified outcomes. P0 remains OPEN; do not advance P1.


## P0 exit-gate re-evaluation — 2026-12-12

**Result: PASS under the documented platform durability contract.**  
**Current branch head:** `4d8b1e9d8cc36a4e5d8de2e923ce65502ac78a02` (code tree identical to the tested head `a7c08b6d5e3f1d453b5d1d161468f024969c2970`)  
**Exact-head CI evidence:** [run 48877414020](https://github.com/ivanUri/kokob/actions/runs/48877414020), all jobs PASS.  
**PR:** [#4](https://github.com/ivanUri/kokob/pull/4), base `main` at `b00cb6b01139bb53cdbb060edba5c8bc39feb4f5`.

### P0 closure evidence

- WAL transaction framing, hash-chain, segment footer and recovery invariants are covered by unit tests and Linux process-kill tests.
- Read-only open/verify can inspect a torn or incomplete final WAL tail without modifying it. It reports `recovery_required`; writable open performs recovery.
- Invalid checkpoint slots are counted and diagnosed. An older valid slot can be selected. Missing/corrupt/mismatched catalog images fall back to WAL replay and are reported as derived-checkpoint fallback, not authoritative WAL corruption.
- Inventory checks current catalog and named snapshot roots, verifies reachable physical blobs, detects corrupt orphans, malformed shards/filenames, stale temporary files and unexpected/symlink entries. It does not follow symlinked object/shard entries.
- MemoryFault models durable bytes separately from durable directory entries, plus seeded operation-index/fault-kind schedules and before/after-effect outcomes for create/write/sync/directory-sync/rename/link/truncate/remove and namespace loss.
- Crash hooks cover blob publication, WAL/commit, checkpoint and catalog-image atomic publication, segment footer and rotation boundaries. Multi-operation visibility is all-old/all-new.
- Cross-process writer lock tests pass on Linux/macOS (POSIX) and Windows (`LockFileEx`). Exact-head build/unit tests pass on all three OS.
- Linux process-kill recovery and deterministic persistence-boundary matrix pass.

### Integrity reachability policy

- Roots are the current catalog and named snapshots in the committed snapshot registry.
- References found only in superseded historical WAL operations are history, not reachability roots. KokoB does not promise restoration of arbitrary historical catalog states from WAL alone.
- An orphan is a physical object outside current roots. Orphan classification is diagnostic only; it is not deletion authorization. Garbage collection remains deferred until a separate retention and mark/sweep design exists.

### Verification CLI contract

`kokob verify --json [store]` is read-only. Status/exit codes:

- `healthy` / 0
- `operational_error` / 1
- `recovery_required` / 2
- `corrupt` / 3
- `degraded` / 4

Invalid derived checkpoints, checkpoint-image fallback and stale atomic temporary files are `degraded`, not authoritative WAL corruption. A recoverable final WAL tail is `recovery_required`. Missing/corrupt reachable data, WAL corruption and unexpected namespace entries are `corrupt`.

### Platform contract

Linux/macOS support directory metadata sync. Windows directory metadata flush remains unsupported; this is explicitly excluded from the supported durability contract and reported by `directory_sync_supported=false` and `status=degraded`. File sync alone is not represented as full namespace durability. Process-kill testing is not power-loss evidence.

### Remaining limitations

- No automatic orphan deletion or garbage collection.
- No historical restore guarantee for superseded WAL-only references.
- Process-kill crash matrix currently runs on Linux; macOS/Windows build/unit and cross-process lock tests pass.
- No power-loss guarantee is claimed.
- P1 content-engine work is separate; this batch did not advance it.

P0 is ready for merge. Continue P1 only as a separate phase after the P0 merge and handoff review.


## Follow-up hardening — 2026-12-12 04:23+07

- Last fully green CI: [48878638617](https://github.com/ivanUri/kokob/actions/runs/48878638617), code head `e7bedddfb068873963b0e598df1b15195c04518d`.
- `5508656` adds aggregate encoded mutation preflight before copying payloads or verifying blobs; regression uses repeated references to a shared 1 MiB input. Test type corrected in `cbf76ad`.
- `9d0f784` hashes the bytes actually returned by object get, rejects size changes, and verifies/syncs an existing duplicate on the same no-follow file handle.
- Latest code SHA: `cbf76adea7bd3f17420697a645787d2be7b0cfb1`. Latest changes are pushed, but exact-head CI has not yet been verified. Do not merge or certify this updated tree on the basis of the previous green run. The Windows directory-sync limitation remains.
- Resume: inspect exact-head CI, fix failures if any, merge PR #4 only on green; then audit existing P1 content code without repeating implemented primitives.


## P1 streaming content batch — 2026-12-12

- P0 merged into main at `a9b2050b49ae82dc34d7b69c98ea141bae300dc1` after all three platform jobs passed on PR head `b90f45f9101147fb4c5aaa72b9734df9784f76cd`, [CI 48878963858](https://github.com/ivanUri/kokob/actions/runs/48878963858).
- Branch: `feature/p1-streaming-content-engine`; code commit `fcf3f2cf7cfaa268a7b81a32a2f4ade18d3a5a07`.
- P1.1/P1.4 partial: bounded chunk-buffer writer with incremental SHA-256, write/finish/abort/deinit lifecycle, manifest entry cap enforced before publishing another chunk, putFile streaming, verified export via atomic replacement, verify without allocating the whole blob. Existing put/get convenience APIs share the same pipeline; get still intentionally allocates the returned blob.
- P1.4/P1.5/P1.6 partial: duplicate chunks are verified before reuse, pack reads refuse final symlinks, uncertain pack publication poisons the writer until reopen.
- Added tests for split writes, duplicate identity, cancellation without manifest, empty blob, file roundtrip and preserving the old export destination on missing chunk.
- Compatibility: existing v1 pack and manifest formats retained. A different chunk configuration for an already-published blob can still yield ManifestCollision; no automatic re-encoding or GC. Caller must serialize access; writer borrows Store and must deinit before Store deinit.
- Verification: new code and tests UNVERIFIED until CI reports results. Local build unavailable in this connector environment.
- Next: verify CI, fix regressions; implement bounded multi-record pack publication (currently one chunk per pack), robust index rebuild and alternate-config reuse policy; integrate chunked references with Engine WAL only after publication durability and migration semantics are defined. Then compression, metrics and RSS benchmarks. P1 remains OPEN.


## P1 implementation batch — 2026-12-12

**Status: IMPLEMENTED / UNVERIFIED for the implemented scope. P1 exit gate remains OPEN.** No build, test, CI polling or benchmark execution was performed in this batch, at the user's request. Do not infer a successful build from these commits.

- Branch: `feature/p1-streaming-content-engine`, PR [#5](https://github.com/ivanUri/kokob/pull/5). P0 merged at `a9b2050b49ae82dc34d7b69c98ea141bae300dc1`; P1 was not merged at the time of that batch; now merged.
- `fcf3f2c`: streaming writer, incremental SHA-256, file import/export, cancellation and regression tests.
- `e27abc9`: immutable multi-record packs, atomic rotation, sealed envelope, index rebuild, positional reads, optional Zstandard.
- `eeba188`: Engine/WAL integration, mixed loose/packed snapshots, partial read and integrity metrics.
- `5658bc9`: manifest v2 with full chunk configuration, v1 decoding, typed blob boundaries, golden chunking vector, referenced/physical byte counters.
- `5e38b89`: Linux P1 process-kill script, mixed codec/rotation/missing-pack/corruption tests, deterministic CLI benchmark and CDC insertion test.
- Latest code `a98cd2949b1c7542590a7457cfdd0507f2795f85`: typed pack boundaries, canonical hex parser and explicit directory-sync barrier before committing packed references.

| Task | Implementation state | Remaining gate |
|---|---|---|
| P1.1 Streaming | Bounded writer; import/verify/export; finish/abort; convenience API | Runtime RSS, short-I/O and cancellation fault coverage |
| P1.2 Chunker | Fixed and gear v1; golden/split/insertion tests; versioned config | Measured fixed vs gear comparison; gear is not FastCDC |
| P1.3 Identity | Typed BlobId/ChunkId/PackId boundaries; logical SHA-256 unchanged | API review |
| P1.4 Chunk storage | Ordered manifest; first layout wins; reconstruction, range read, WAL ordering | Cross-version/crash evidence |
| P1.5 Pack storage | 16 MiB immutable batch packs; versioned header, SHA-256 seal, atomic rotation | Crash/corruption tests unrun |
| P1.6 Content index | Rebuildable locator index; offsets, stored/logical length, codec; duplicate verification | Scale/rebuild performance; no persisted checkpoint |
| P1.7 Compression | Optional system libzstd, threshold, level, savings, frame/size/digest validation | Pin distribution dependency; linked builds unverified |
| P1.8 Metrics | Verify JSON counters and ratios; benchmark script and RSS budget | Execute benchmark and report measured results |

Existing `put` stays loose; explicit `put-chunked`, `put-fixed`, `put-zstd` opt into packed ingestion. WAL/catalog keep canonical hex SHA-256. New reader accepts legacy v1 raw packs/manifests; older binaries cannot read new sealed packs/v2 manifests. Loose representation is preferred when present; fall back only on missing loose source, not corruption. Physical/orphan counts count representations; reachable counts distinct digests. Index rebuild fails closed on corrupt/missing packs, potentially returning a corrupt status/error name rather than complete per-blob diagnostics. Range reads authenticate touched chunks and manifest framing, not the complete blob.

Limits: 1 GiB blob, 65,536 manifest entries, 4 MiB logical chunk, 16 MiB pack, 1,048,576 unique index entries. RSS scales with index size, not measured. Abort may leave sealed orphan packs; never delete automatically. No persisted index checkpoint, GC, repack, automatic migration, multi-writer or power-loss certification. Windows namespace sync unsupported. Optional libzstd is not vendored/pinned; builds without `-Dzstd=true` reject compressed packs. Upstream reference https://facebook.github.io/zstd/doc/api_manual_latest.html. Default codec raw; packed algorithm gear_v1. No FastCDC equivalence or performance superiority claimed.

### Verification commands (run when user requests)
```sh
zig build
zig build test
zig build -Dzstd=true
zig build test -Dzstd=true
zig build -Dcrash-hooks=true
bash scripts/test-p1-crash.sh
zig build -Doptimize=ReleaseFast -Dzstd=true
python3 scripts/benchmark-p1.py --zstd --mib 16 64 256 --rounds 3 --build-mode ReleaseFast --filesystem <filesystem>
```
The Zstd commands require compatible system libzstd. Re-run P0 regression matrix. Record exact commit, OS/filesystem, linked codec version, throughput, latency, peak RSS and exact reconstruction; `--rss-limit-mib` enforces an explicit Linux budget. Cache is uncontrolled. No CI check until requested. Fix failures before certification; P1 was subsequently merged at user request without verification; exit gate remains OPEN.


## P2 Versioned Object Engine — implementation batch 2026-12-12

**Status: IMPLEMENTED / UNVERIFIED for the scope below. P2 exit gate OPEN. P1 exit gate remains OPEN.** User requests code-first development: no local build, unit test, CI polling, or benchmark execution in this batch. No successful runtime result is claimed.

Branch: `feature/p2-versioned-object-engine` (stacked on P1 head `92d2403c97689e75f8fa77103e95e9380f7e3182`, PR #5). P0 remains merged into main at `a9b2050b49ae82dc34d7b69c98ea141bae300dc1`. P1 and P2 were not merged at that time; now merged.

| Task | Implemented | Remaining validation / limits |
|---|---|---|
| P2.1 Namespace | Explicit create/list, case-sensitive portable names, namespace-qualified keys | No rename/delete or access-control isolation |
| P2.2 Object identity | Deterministic 128-bit domain-separated IDs, stable through deletion/recreation/restore | Store-scoped, not globally random UUID; no rename |
| P2.3 Immutable revision | BlobId, parent, opaque metadata, event ordinal, tombstone; packed/loose storage | No wall-clock timestamp; ordinal is version event order, not physical WAL sequence |
| P2.4 History | Direct lookup by revision ID, parent-chain history, head/last separation | Full history retained; no retention pruning |
| P2.5 Metadata | Opaque revision/snapshot bytes (64 KiB), CLI hex representation | No schema/index/encryption; no mutable object metadata |
| P2.6 Snapshot | Immutable full namespace / explicit-set manifest, consistent heads, duplicate/cross-namespace validation | No snapshot parent lineage; full snapshot copies head references |
| P2.7 Tags, compare, restore | Transactional create/move/delete tags, revision diff flags, snapshot diff counts, head restore and new revision restore | No content/text diff, branching or merge; snapshot restore changes heads without rewriting history |
| P2.8 Import/export | Version journal + SHA-256-named logical blobs; completion marker last; atomic import of graph into empty P2 state | No merge/import into nonempty graph, no legacy catalog export, no signed archive; source/destination directories exclusively caller controlled |

### Implementation and recovery
- `ca9c5c8`: canonical binary version events, typed identities.
- `0f8af07`: immutable event journal and projection, namespace/object/revision/snapshot/tag operations.
- `5f1b2c2`: Engine staging and WAL operation types 4 (event), 5 (whole validated journal import); historical retention roots.
- `f92293d`: portable bundle with content hash verification, engine reopen/import tests.
- `246c794`: version CLI, verify JSON counters, namespace/snapshot/tag and atomic-batch tests.
- `8785a138398b7f78aec150c00eb8abfcee73bfb6`: direct parent-chain history, independent replay projection comparison, snapshot inspection CLI, Linux process-kill script.

All P2 metadata is authoritative only in committed WAL operations. Existing legacy catalog and named snapshots remain independent compatibility APIs. No automatic migration. On open, P2 state is rebuilt by a full WAL scan independently of existing catalog checkpoint; P2 state is not included in the legacy checkpoint image. `transactVersions` preflights size, stages a clone of the event projection, validates new content references, then uses existing Begin/Operation*/Commit. After durable commit publish staged state; failed commit never publishes it. Clone and replay cost grows with history: 32 MiB event journal / 65,536 events, 65,536 snapshot entries, 64 KiB metadata. Full snapshots copy only IDs, not blob bytes; no structural-sharing optimization beyond immutable content references. Evaluate persistent structure/checkpointing once measured, not introduce an unverified second metadata authority.

IDs: namespace derives from name, object from namespace ID and name, snapshot from namespace/name (immutable, cannot reuse name); revision from domain, canonical event, event ordinal. Collision checks on insertion. IDs are deterministic across journal export/import; separate stores may independently derive equal IDs. Names case-sensitive, existing safe-name rule. Parent is last chronological revision; namespace restore moves visible heads (full clears unlisted; explicit set overlays listed), preserves last and historical revisions. Revision restore appends new revision with prior content/metadata. Tombstone has no blob. Tags never cross namespaces. P2 root policy includes every immutable non-tombstone revision in addition to legacy roots. Superseded legacy WAL-only digests still are not retention roots. No GC or deletion of physical blobs.

Bundle: `versions.kovj` KOVJ v1 with framed canonical events and SHA-256 footer plus `<digest>.blob` logical bytes. It transports P2 state only; no pack IDs, offsets or compression dependency. Import validates graph and every blob before one WAL commit. Failed export can leave incomplete directory; journal marker is last; failed import may leave physical orphans. Requires exclusively controlled empty destination and immutable source during import. Existing readers do not support P2 WAL types; older binaries must not open/write upgraded stores (forward-compatibility guard not implemented). Import limit must also fit one WAL transaction.

### Verification — deferred
```sh
zig build
zig build test
zig build -Dzstd=true
zig build test -Dzstd=true
zig build -Dcrash-hooks=true
bash scripts/test-crash-boundaries.sh
bash scripts/test-p1-crash.sh
bash scripts/test-p2-crash.sh
```
Optional codec requires compatible system libzstd. Run platform lock tests and P1 benchmark per previous handoff. P2 tests cover reopen/checkpoint replay, mixed packed and loose revisions, retained history, namespace isolation, explicit/full snapshot, tags, tombstone, diff, journal corruption, import/export identity, all-or-nothing invalid batch and projection divergence. Linux crash script exercises pack/manifest/WAL publication and asserts matching head/history/reachability; all tests are UNVERIFIED. Additional gate: malformed/corrupt bundle and failure-injection import tests, version scale/replay memory benchmark, old-reader compatibility barrier review. Do not mark exit gates passed until evidence exists.

Next: P3 maintenance/GC design and implementation only with explicit retention policy; until P1/P2 tests are run, any new development is unverified. Never auto-delete historical P2 revisions or their blobs.


## P3 Maintenance Engine — implementation batch 2026-12-12

**Status: IMPLEMENTED / UNVERIFIED for the scoped functions below. P1/P2/P3 exit gates OPEN.** User requested code-first, no CI inspection, local build, test, or benchmark execution in this batch. No runtime, durability, or reclaimed-space measurement is claimed.

Branch: `feature/p3-maintenance-engine` (stacked on P2 `56cae9b6a2ba4a2f21549653a58bce8492c01e27`, PR #6, which stacks on P1 PR #5). At the time of this batch, P0 alone was merged and verified at `a9b2050b49ae82dc34d7b69c98ea141bae300dc1`.

| Task | Implemented | Remaining limits / verification |
|---|---|---|
| P3.1 Integrity verification | Existing read-only verifier shares retention root enumeration with maintenance; pinned blob counters and fail-closed maintenance gate | Full P1/P2/P3 regression; no forensic salvage |
| P3.2 Explicit repair | Rebuild both derived checkpoint/image slots from verified WAL; supported final-tail recovery; loose-blob repair from hash-matching caller source | No authoritative WAL/pack/manifest salvage; no auto-repair of unknown entries |
| P3.3 Retention and pins | Global BlobId pin/unpin via existing version WAL events 7/8; include current pins in version bundle; preserve all P2 revision bytes | No age/count-based history pruning or persistent external leases |
| P3.4 Mark-and-sweep GC | Read-only dry-run, SHA-256 plan token, exclusive writer replan, canonical orphan loose blob/manifest deletion, sync each parent | No deletion from truncated diagnostic list; no automatic GC |
| P3.5 Stale temporary cleanup | Same token gate; only recognized atomic temporary files in state, objects shards, manifests, packs | Unknown files and arbitrary tmp directory never deleted |
| P3.6 Pack compaction | Mark every surviving manifest; keep canonical live chunk record; rewrite and sync sealed replacement at same pack ordinal; drop dead/duplicate records | Not cross-pack consolidation or pack-file count reduction; empty sealed packs retain ordinal |
| P3.7 Migration | Explicit loose-to-packed migration preserving logical SHA-256; copy by default, opt-in retire loose after durable packed verification; compact can seal legacy raw packs | No bulk/offline format downgrade, no automatic legacy catalog-to-P2 conversion |
| P3.8 CLI and tests | JSON plan/result; pin/repair/migrate CLI; unit regressions and Linux process-kill matrix | All unrun; destructive operations blocked where directory fsync unsupported |

### Commits
- `0f4f07f`: transactional pins, shared roots, bundle same-handle ingestion.
- `f7183c8`: maintenance guards, verified loose repair, handle ingestion, sealed-empty pack support.
- `3df80c4`: chunk marking and deterministic pack rewrite.
- `cd64a95`: bounded plan/apply, GC, cleanup, compaction, migration.
- `6c8ae58`: explicit checkpoint repair and manifest namespace durability barrier.
- `b1ba855`: maintenance CLI.
- `3370eac`: regression tests and handle safety refinements.
- `ff31bd9265b39c2c0b1d4cd3cb90805f664cc204`: Linux P3 process-kill script.

### Safety contract
- Retention roots: current legacy catalog, named legacy snapshots, **every** immutable non-tombstone P2 revision, current explicit pins. P2 tags and snapshots transitively reference those revisions. Historical legacy WAL-only references are not retained unless rooted/pinned. No history pruning.
- Dry-run opens read-only; apply is opt-in via exact SHA-256 token. Plan hashes mode, store path, WAL anchor, sorted canonical relative action paths, sizes and before/after file hashes. Recompute under exclusive Engine lock, never trust caller action paths. Reject active transaction/stream batch, poison, recovery-needed, missing/corrupt content or unexpected namespace entries. Max 65,536 actions; fail closed rather than silently truncate. Fingerprints bounded at 1 GiB per file. Existing writable open may perform its supported final-tail recovery before maintenance applies; a stale token never authorizes GC/compaction.
- GC only removes unrooted physical loose/manifest representations. It does not delete packs. Compaction marks **all surviving manifests**, including any unswept orphan manifests. Sync manifest directory/root before reclaiming absent-manifest chunks; preserve first canonical live locator in the original ordinal. Each atomic replacement prefix remains independently readable after reopen; offsets may change and cache is invalidated. Retain empty sealed packs (48 bytes). No cross-pack merging yet; a max-sized legacy pack that cannot fit a seal remains unchanged.
- Cleanup only recognizes the existing atomic temporary naming contract in known directories. Unknown files block apply. Repair checkpoint regenerates only derived slots from independently verified WAL projection; external loose repair checks exact digest before and while writing; does not claim to repair corrupt packs or manifests. Full-store verification remains separate.
- Migration verifies source using same no-follow handle, verifies and syncs packed destination before optional loose retirement. Old readers may not support packed/P2/P3 formats. Require backup and compatible binary before destructive actions. No forward-compatible old-binary guard exists yet.
- No automatic destructive maintenance. POSIX directory metadata sync is required for apply/repair/migrate; Windows can dry-run, verify, and use existing normal WAL/pin durability contract but destructive commands return DirectorySyncUnsupported. Process-kill tests do not prove power-loss safety. Engine lock is the supported concurrency boundary; external filesystem edits and standalone writers bypassing it are unsupported.

### Deferred verification
```sh
zig build
zig build test
zig build -Dzstd=true
zig build test -Dzstd=true
zig build -Dcrash-hooks=true
bash scripts/test-crash-boundaries.sh
bash scripts/test-p1-crash.sh
bash scripts/test-p2-crash.sh
bash scripts/test-p3-crash.sh
```
Run platform lock tests, P1 benchmarks, malformed-bundle/format compatibility tests, and maintenance large-store resource/space amplification benchmarks. P3 tests added for stale plan rejection, pins, tombstone history retention, orphan manifest removal before chunk compaction, canonical record retention, repeat compaction, corrupt source rejection, loose migration/retire, temp cleanup, derived checkpoint repair. Crash matrix covers before/after unlink, pack replace/sync, migration, external repair and checkpoint/image publication. No CI or tests inspected/run. Do not certify P3 exit gate without evidence. P4 can proceed as unverified code-first work if requested; cross-pack consolidation, old-reader barrier, retention pruning policy, and forensic repair remain separate follow-ups.


## P4 Performance & Developer Experience — implementation batch 2026-12-12

**Status: CORE IMPLEMENTED / UNVERIFIED; P4 is partial and exit gate OPEN. P1/P2/P3 exit gates also OPEN.** No build, tests, CI inspection, or benchmark execution at the user's code-first request. No measured speedup or memory reduction is claimed.

Branch: `feature/p4-performance-sdk`, stacked on P3 head `49123cfafee7dd3e3cb425d94444e3735c9b3c89` (PR #7), P2 PR #6, P1 PR #5. At the time of this batch only P0 was verified and merged; all four subsequent PRs are now merged, not verified.

| Work item | Implemented | Remaining work |
|---|---|---|
| P4.1 Batch commit | Atomic multi-file batch, preflight names/budget, one WAL commit, per-transaction digest validation reuse; selective catalog/registry staging | Group commit across independent transactions, benchmark |
| P4.2 Checkpoint scheduling | Transaction/operation thresholds, explicit checkpoint, deferred mode, retry after derived image error | P2 checkpoint image, time/byte-based scheduling, replay optimization with checkpoints |
| P4.3 Read concurrency | Existing shared-lock independent readers; optional nonblocking lock acquisition; SDK independent sessions; parallel reader benchmark | No reader/writer overlap, no shared-handle concurrency, cross-platform evidence |
| P4.4 Bounded cache | Opt-in per-reader authenticated chunk LRU, max 64 MiB payload / 256 entries, owned copies; counters, verify bypass | Profile memory incl. overhead and cache hit rate; manifest/index cache deferred |
| P4.5 Memory/syscall optimization | Immutable event-prefix borrowing with copied version maps; allocation-free ownership adoption after WAL commit; pre-reserve catalog clone; optional WAL handle reuse within transaction | Persistent maps, frame coalescing, I/O and allocation profiling |
| P4.6 Performance benchmarks | Seeded comparative CLI benchmark, batch/checkpoint/handle/cache modes, parallel readers, throughput, latency, Linux RSS, exact range SHA-256 and verify checks | Run measured benchmarks; index alternatives, single-file vs segmented layout comparison, amplification instrumentation |
| P4.7 Zig API | Versioned SDK facade candidate with typed IDs, store sessions, legacy/versioning, maintenance, checkpoint and range APIs; Zig package module/example | API/error/ownership stability review and compile evidence |
| P4.8 Integration | JSON perf CLI, Zig example, optional static C identity helper ABI/header/example | Full C store handle/I/O ABI, Rust/Node bindings deferred; compile/link tests |

### Code commits
- `5eb1c01`: checkpoint options, selective staging and multi-file batch.
- `ad96aaf`: bounded authenticated chunk LRU.
- `7032148`: read cache integration and full-blob/touched-chunk range APIs.
- `f8091f3`: nonblocking lock option, WAL handle reuse, catalog capacity reservation.
- `8c15736`: public Zig SDK facade and session tests.
- `b24651f`: session performance CLI.
- `91183b0`: package, examples, optional C identity ABI, CLI wiring, close WAL handle on sync.
- `e65fc72`: borrowed immutable journal staging and ownership adoption.
- `d9ce4317e9889acb5505621b9ba04b29aadc8e28`: maintenance SDK, regression tests, comparative benchmark and Linux crash matrix.

### Safety and performance contract
- Default checkpoint every transaction, cache off, WAL handle reuse off, blocking locks. Options are per handle, not persisted. Zero transaction/operation thresholds means explicit checkpoint only (except retry of a previously failed checkpoint image). Every successful WAL commit still fsyncs; no asynchronous acknowledgment or relaxed durability. Checkpoint failures do not roll back committed data. No implicit checkpoint on close.
- Batch file API is atomic for references within one transaction; source blobs are published first and may become orphans on failure. CLI ingest with several batches may commit a prefix if a later batch fails. Reject duplicate keys within a batch. Validation reuse is per transaction, never a cross-transaction durability shortcut. Catalog and registry are staged only if their operation types change; version stage copies projection maps but shares immutable existing event allocations, transfers ownership only after WAL commit. On failure only newly allocated events are freed. No allocation is required for adoption.
- Read-only handles coexist under shared store lock, writer exclusive. Nonblocking acquisition can return lock error; handles are single caller/thread, not thread safe. Reuse WAL handle only while exclusive Engine lock exists, closes on sync/rotation/release; preserves original write/fsync ordering and crash hooks.
- Cache is opt-in and per read-only Engine handle. Budget measures cached payload bytes (not allocator/map/returned-copy overhead). No cached mutable references escape. All verification and writes bypass cache, and full-range strict reads bypass cache. Cached get/export still verify full logical content digest from returned bytes, but not necessarily current physical disk; supported store-lock contract prohibits external edits. Strict full range reads whole content from disk and returns only requested interval. Packed touched-chunks reads authenticate only touched chunks + manifest framing; no full-blob SHA-256 proof. Loose reads always authenticate entire blob.
- No on-disk format change introduced by P4. P2 full version replay remains required; when no checkpoint is restored, combined replay avoids redundant full traversal. Version staging still O(history map size); no persistent index or compacted WAL. No claims of performance improvement without measurements.
- SDK is candidate `0.1.0` API, module `kokob` with `Store` facade and typed IDs. Caller owns allocator and std.Io, closes handle exactly once, frees returned buffers via matching methods before close; no concurrent method calls on one handle. Maintenance plans own memory and require deinit. C ABI v1 is **identity/hash only**, caller-owned fixed buffers and status codes; no store lifecycle or I/O runtime exposed, not a full C SDK. Build with `-Dc-abi=true`. No language binding release yet.

### Verification — deferred
```sh
zig build
zig build test
zig build -Dzstd=true
zig build test -Dzstd=true
zig build -Dc-abi=true
zig cc -Izig-out/include examples/identity.c zig-out/lib/libkokob_identity.a -o /tmp/kokob-identity
/tmp/kokob-identity
zig build example -- /tmp/kokob-example input.bin output.bin
zig build -Dcrash-hooks=true
bash scripts/test-crash-boundaries.sh
bash scripts/test-p1-crash.sh
bash scripts/test-p2-crash.sh
bash scripts/test-p3-crash.sh
bash scripts/test-p4-crash.sh
zig build -Doptimize=ReleaseFast
python3 scripts/benchmark-p4.py --objects 128 --object-kib 64 --rounds 3 --readers 4 --build-mode ReleaseFast --filesystem <filesystem>
```
C link command shown for POSIX; platform paths/link flags may differ. Optional Zstd requires compatible system libzstd. Run P0 platform lock tests, prior P1 benchmark and P2/P3 outstanding gates too. P4 crash script tests atomic two-key batch with manual checkpoint and handle reuse at five WAL publication boundaries. Benchmark timings include process startup and report per-session latencies (not per-operation tail latency); uncontrolled OS cache; no measured results yet. Add separate per-operation latency, amplification, index/layout comparisons before declaring P4 complete. Cross-platform CI/build and C linkage are unverified. P4 remains OPEN, no merges requested.

Next (superseded by NEXT_WORK.md): finish remaining P4 items and/or concentrated verification on user's request. Do not certify P1–P4 without evidence.


## A1 — Version checkpoint shadow candidate (2026-12-12)
**Implemented on main; UNVERIFIED.** Production source head `4fbbf04df2a3bb8c013580367b72542c0f7c3077`. No build, test, CI inspection or benchmark run at user request.
- `891218a`: bounded KOVC v1 envelope, exact generation/sequence/transaction/operation/digest anchor, length/count checks and SHA-256 footer over canonical KOVJ journal.
- `4886f80`: explicit Engine/SDK create and inspect APIs; independent WAL prefix/suffix shadow replay; recognized sidecar file; CLI.
- `4fbbf04`: regression tests for missing/stale/truncated/valid-but-divergent image, empty anchor, suffix replay, revision/tombstone/snapshot/tag/pin state and legacy KOCI v1 decode; Linux publication crash script.

**Recovery contract:** normal open continues to rebuild P2 from authoritative WAL. Normal checkpoint does not create or consume KOVC. Explicit create verifies WAL and projection, publishes a fresh legacy checkpoint anchor, then atomically writes/syncs `state/version-shadow.bin` under exclusive lock. Creation requires supported directory sync. It can advance the legacy checkpoint even if shadow publication fails. Inspect compares the candidate against the independently reconstructed prefix before replaying committed suffix; it also compares the final reference projection to live state. It never replaces live state or changes log counters. Missing/no anchor, stale, invalid, prefix mismatch, suffix mismatch and matched are explicit statuses. Operational I/O and authoritative WAL errors propagate. Inspect is read-only when opened through CLI; no auto-repair. A newer legacy checkpoint makes a prior sidecar stale even if older anchor is still present. Candidate file is recognized by current inventory, but normal verify does not certify it; use explicit inspect. Older binaries may flag this sidecar as unexpected. No WAL truncation or history pruning.

This is a **journal checkpoint candidate**, not a serialized persistent map. It still replays KOVJ events to reconstruct the projection; shadow performs additional independent WAL work deliberately. No startup speedup is claimed, and no recovery acceleration has been enabled. Maximum envelope is 32 MiB journal + 164 bytes; memory also includes live and shadow projections plus WAL segment scans. Future activation requires exact-head build/tests, verified compatibility, prefix/anchor checks, independent equivalence, fault/crash evidence and measured replay costs.

Commands:
```sh
kokob perf .kokob version-checkpoint-create --apply
kokob perf .kokob version-checkpoint-inspect
# Later, when user requests verification:
zig build test
zig build -Dcrash-hooks=true
bash scripts/test-version-checkpoint-crash.sh
```
Inspect emits JSON; non-matched status exits nonzero. Creation is explicit only; no production use recommendation before validation. Tests are authored, not executed. Next code-first group: A2 read-only SDK completeness.


## A2–A8 code-first batch — 2026-12-12

**Implemented scope merged directly into main, UNVERIFIED.** Latest source head `f140dfc827b7ec436b52761c499b202f2d28bcfe`. No build, tests, CI inspection, linking or benchmark execution. P1–P4 gates remain open; A1 default recovery remains disabled. All A-group code-first tasks now have an implementation or harness for their specified safe scope. Further persistence/concurrency changes remain gated.

| Task | Source / status |
|---|---|
| A2 | `src/sdk/query.zig`: owned revision metadata, namespace/object/snapshot/tag/member pages, lookups, chronological history pages and scoped cursors. Max 1024 rows/page. Cursor fingerprint covers journal and query; changes invalidate cursor. ID-ordered lists gather/sort matching rows (bounded by P2 state); history page scans revision order. No persistent secondary index. |
| A3 | `src/sdk/changes.zig`: detailed snapshot diff and restore preview, sorted by object ID, before/after revision IDs; full restore clears unlisted heads, selected restore overlays. Preview never mutates state and is not an apply token. |
| A4 | `src/storage/format_inspector.zig`, CLI format: bounded offline inspection of WAL frames, checkpoints, catalog images, journals, manifests and packs; bundle inspection verifies referenced logical blobs. Unknown formats rejected. Local WAL chain is not whole-store/transaction verification. Zstd-disabled builds can inspect compressed framing but not content. |
| A5 | `RuntimeStats`, backend I/O counters and publication bytes: logical ingest, newly published loose/pack/manifest bytes, WAL/derived writes, read work, sync/handle call counts, catalog staging bytes and borrowed journal bytes. Counters are per handle, not OS-level measurements. Partial failures, import/migration/repair and some content I/O paths are not fully accounted. |
| A6 | `src/sdk/tree_manifest.zig`, `examples/artifact.zig`, `examples/state.zig`: pure logical path key and canonical application payload manifest, atomic legacy artifact batch, revision/snapshot rollback preview example. No filesystem traversal or automatic restore. |
| A7 | `scripts/benchmark-a7.py`, `scripts/test-a7-bundle.py`, perf replay CLI: synthetic hash/sorted/LSM-run and single/segmented layouts, real optional replay scaling, per-lookup latency, malformed bundle and import crash / maintenance gate tests. Python prototype memory is tracemalloc, not RSS. No measured selection or production layout change. |
| A8 | `src/c_api.zig`, `include/kokob.h`, `docs/C_ABI_CONTRACT.md`: additive stateless identity helpers, feature/version negotiation, stable status names, independent golden vectors and future opaque handle design. Full store lifecycle C ABI deliberately not implemented. |

Commits: `b9ca847` A2/A3, `f31f466` A4/A5, `0a0aa1a` A6, `bd26085` A7/A8, `f140dfc827b7ec436b52761c499b202f2d28bcfe` query/history and publication-accounting refinement. No new authoritative on-disk format. KOTM is an application payload, not an engine manifest; its digest references do not create GC roots automatically. No new durability relaxation.

### Deferred validation commands
```sh
zig build
zig build test
zig build -Dzstd=true
zig build test -Dzstd=true
zig build -Dc-abi=true
kokob format capabilities
kokob format inspect <file>
kokob format bundle <bundle-dir>
zig build example-artifact -- <fresh-store> logical/path <input>
zig build example-state -- <fresh-store> <before-file> <after-file>
python3 scripts/benchmark-a7.py --bin ./zig-out/bin/kokob
python3 scripts/test-a7-bundle.py
zig build -Dcrash-hooks=true
python3 scripts/test-a7-bundle.py --crash
bash scripts/test-version-checkpoint-crash.sh
```
Run P0–P4 regression and crash scripts, optional codec and C linkage, platform locks, resource and throughput benchmarks from earlier handoffs too. Scripts and tests are authored, unrun. Next: concentrated verification only when requested; fix findings before enabling recovery or destructive features. No unverified speedup claim.


## Logic audit — loose reference durability (2026-12-12)
- Production commits `fb584acc72c7516e1761ded15da7cc8340c3e5c5`, `ccda3e09856a6e1c6411484ff49c622e8d370d32` on main.
- Fixed asymmetric commit validation: loose objects previously only hashed, while packed references re-established directory durability. A loose orphan left after a failed namespace sync could be referenced by a subsequent durable WAL transaction. Commit validation now verifies and syncs the same file, then syncs shard, objects and root directories before WAL publication. Windows retains documented directory-sync exclusion. Loose verification also rejects a changed file length.
- Regression test authored for intact orphan and corrupt loose content. Build/tests/CI deliberately not run or evaluated in this batch at user request. Invariant statically reviewed, not experimentally verified. P0 integrated exit gate remains OPEN.
- Next: review checkpoint trust/fallback, maintenance retention and pack publication, then run targeted durability fault injection when verification resumes. No claim of complete audit.


## P0/P1 logic audit batch 2 (2026-12-12)
- `993b5771`: compare recovered checkpoint projection against independent WAL replay; rebuild on projection mismatch. Extra replay cost accepted for correctness; suffix replay errors before comparison remain a follow-up.
- `5a98428a`: checkpoint generation is advanced only after successful atomic write; `8c546977`: regression test for rename failure and retry.
- `0cc62d1c`: reject writable content store access when WAL is poisoned.
- `abaa90b3`: packed file ingestion independently hashes source again before manifest publication to detect same-length changes; not a filesystem snapshot guarantee; extra read cost.
- GC retention roots and maintenance plan revalidation inspected; no change made to these paths in this batch. No build, CI evaluation or tests executed per current user direction. All new changes implemented/unverified; no exit gate closed. Next: checkpoint suffix failure fallback, streaming handle lifecycle, pack publication fault tests, then targeted verification.


## P0/P1 logic audit batch 3 (2026-12-12)
- `dd3a9528`: supersedes batch 2 checkpoint suffix path; always reconstruct authoritative state from full WAL replay, never apply suffix to an untrusted derived image. Checkpoint acceleration deliberately disabled on this path; stale image semantic diagnostics are limited to tip checkpoints. Legacy migration remains separate.
- `c9a7f4b0`: standalone packed put now syncs publication directories and store root before reporting success.
- `13fb1af8`, `7c6c193d`: closed batch/writer cleanup uses captured allocator instead of dereferencing potentially destroyed store; regression test authored. Active writers still require live store.
- Static review only; build/test/CI not executed. No exit gate closed. Next: validate full replay compatibility and existing checkpoint performance tests, review manifest/compression bounds and active writer ownership, execute persistence fault matrix when requested.


## P0/P1 logic audit batch 4
- `2ac6053e`: validate direct manifest reconstruction inputs and memory destination length; document uncertain publication.
- `0d776841`: cache clearing preserves active streaming batch backing store; engine destruction still requires callers to close active writers.
- `77007e5d`: regression tests for truncated and concatenated zstd frames.
- `6fc86015`: regression test for checkpoint rename after effect and retry.
- All implemented/unverified. No build or CI evaluation performed. Remaining: pack publication fault matrix, full recovery compatibility, active handle shutdown contract and exit-gate verification. P0/P1 remain open.


## P0/P1 logic audit batch 5
- `3285ad08`: include pack seal prefix in capacity checks; sync store root before publishing in-memory chunk index, preserving poison-on-uncertain-publication behavior.
- `b4167ccc`: additive Engine.close() rejects active streaming batches without releasing engine lock; existing deinit requires all active handles closed.
- `e8be99ca`: regression test for checked shutdown, cache clearing and writer completion.
- Static implementation only; no build/test/CI executed. Remaining: persistence fault matrix and recovery compatibility verification; checked shutdown adoption in SDK callers. Exit gates remain open.


## P0/P1 logic audit batch 6
- `f1edc8c8`: additive Zig SDK Store.tryClose() and active-writer regression test; legacy close remains compatible with caller-owned handle lifetime contract.
- `30c0a6b5`, `d6460c34`, `73e57530`: add pack_root_synced and content_root_synced crash hooks and extend existing Linux P1 process-kill matrix from 10 to 12 boundaries. These are process-kill tests, not power-loss tests.
- Authored/unverified; no build, test or CI execution. Remaining exit-gate work: execute P0/P1 recovery and crash suites, validate full replay compatibility and resolve failures. No gate closed.

## Concentrated verification rerun — 2026-12-12

The requested verification was executed on commit `80ec5be1418a6dcc1562a95864d36d3a8226353c` (macOS 15.3 arm64, Zig 0.17.1). Root and BState builds, unit tests, Zstd, C ABI, lock/process recovery, A7 regressions, native/P1/P4 benchmarks and the 64-file system workload passed. The BState package fingerprint and macOS process-crash harness portability were fixed and regression-tested in this commit.

Linux-only crash matrices were not claimed as PASS and now return explicit skip on non-Linux hosts. See [`reports/performance/`](../reports/performance/) for exact commands/results and remaining limits. Keep P1–P4 exit gates open until Linux crash matrices and clean resource/scale benchmarks are completed.
