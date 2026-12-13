# KokoB Implementation Status

**Last verified:** 2026-12-12 04:16 Asia/Ho_Chi_Minh  
**Branch:** `main`  
**Integrated code baseline:** `721e915f292239c613f94d1a97407a1e20f8b227`  
**Latest P4 source tree:** `fab14dc7e160863ed0c4ce0a3a59bbcde2d82b19` (UNVERIFIED).
**Last verified P0 PR head:** `b90f45f9101147fb4c5aaa72b9734df9784f76cd`  
**Merged PRs:** #5, #6, #7, #8  
**Toolchain:** Zig 0.17.1  
**P0 CI evidence:** [run 48878963858](https://github.com/ivanUri/kokob/actions/runs/48878963858) — all jobs PASS; P1 not checked.  
**Integrated build/test/CI:** Not run or inspected in this session. P0 evidence applies only to its earlier revision.

## Current verification snapshot — 2026-12-13

The current local verification was rerun at commit `3f8662abe7084fde9b7145749ff2e88c8ca40412` on macOS 15.3 arm64 with Zig 0.17.1 and Python 3.15.2. Architecture guard, debug/release builds, Core tests, Zstd build/tests, stateless C ABI build/link/runtime, examples, SE11/SE12, SE13/SE14/SE16/SE17 tests, P1/P4/A7/system benchmarks, BState native tests and BState Python 8/8 tests with `KOKOB_BIN` passed. The default BState Python run is 7 passed plus one documented skip when `KOKOB_BIN` is unset.

This is **PARTIAL**, not a release certification: Linux crash matrices correctly skipped with exit 77 on macOS, and Linux/power-loss/Windows evidence remains open. Exact evidence is in [`reports/verification/PHASE_00_BASELINE.md`](../reports/verification/PHASE_00_BASELINE.md) and its JSON companion. Historical batch notes below remain historical and are not claims about the current head.

## Overall status

**P0 historically PASS; P1–P4 merged, integrated exit gates OPEN (UNVERIFIED). P4 remains partial.**

> **Current integration baseline (2026-12-12):** P0–P4 are merged into main. P0 passed on its earlier verified revision; no build, tests, CI review or benchmark was performed on the integrated P1–P4 tree. Historical batch notes below describe their status at the time, not the current branch state. Use [NEXT_WORK.md](NEXT_WORK.md) for the current execution order.

## Core invariants

- The WAL is authoritative for committed mutations. Catalog and checkpoint images are derived state.
- Transactions are Begin → Operation* → Commit. The commit is durable before the next catalog generation is published.
- A partial write/sync poisons the writer; the store must be closed and reopened before another mutation.
- One exclusive writer is allowed. Multiple shared read-only views may coexist.
- Read-only verification never repairs, truncates, deletes or rewrites data.
- Resource limits and recovery failure behavior are explicit and bounded.

## P0 implementation

### WAL, transactions and recovery
- [x] Versioned record framing, bounded payload, CRC32 and SHA-256 chain.
- [x] Multi-segment WAL with monotonic sequence, footer sealing and cross-segment digest chain.
- [x] Begin/Operation*/Commit validation, transaction ID, operation count and operation digest.
- [x] Reserved bounded batches; maximum 4,096 operations and 60 MiB aggregate payload.
- [x] Writable recovery truncates a torn/incomplete final tail and never applies an uncommitted transaction.
- [x] Read-only open/verify preserves the final tail and reports `recovery_required`; it never repairs the store.
- [x] Multi-operation commit publishes the staged catalog in one state swap after durable commit.

### Checkpoints and durable publication
- [x] Alternating CRC-protected checkpoint slots anchored to WAL sequence, digest and counters.
- [x] Catalog checkpoint image tied to the exact WAL anchor.
- [x] Invalid checkpoint slots are counted and diagnosed; an older valid slot may be used.
- [x] Missing/corrupt/mismatched catalog image falls back to authoritative WAL replay and is reported separately from WAL corruption.
- [x] Atomic publication for immutable blobs, snapshots, checkpoint slots and catalog images.
- [x] Parent-directory sync is used where supported.
- [x] Windows directory metadata sync is explicitly unsupported and surfaced through `directory_sync_supported=false`; verification reports `degraded`.

### Integrity inventory
- [x] Independent WAL/replay equivalence validation.
- [x] Current catalog and named snapshot references are reachability roots.
- [x] Missing/corrupt reachable blobs are reported without aborting the rest of the inventory.
- [x] Corrupt orphan objects, malformed shard names, malformed object filenames, unexpected entries and symlinks are diagnosed.
- [x] Object/shard/segment namespace scans reject symlink entries rather than following them.
- [x] Zig atomic temporary files are classified as stale; verifier never deletes them.
- [x] Diagnostic storage is bounded to 128 entries and reports truncation.
- [x] Orphan classification is informational and never authorizes deletion.

### Fault model and crash testing
- [x] MemoryFault separates durable bytes from durable directory entries.
- [x] Seeded operation schedules target operation index and fault kind; before/after-effect outcomes are reproducible.
- [x] Models create/write/file sync/directory sync/rename/link/truncate/remove, namespace loss and crash restoration.
- [x] Real process-kill hooks cover blob publication, WAL, commit, checkpoint/image atomic publication, segment footer and rotation boundaries.
- [x] Multi-operation crash tests prove all-old/all-new visibility.
- [x] Production segment limit remains 64 MiB; 4 KiB is test-only under `-Dcrash-hooks=true`.

### CLI verification contract

`kokob verify --json [store]` is read-only and returns one of:

| Exit | Status | Meaning |
|---:|---|---|
| 0 | `healthy` | No integrity/recovery/degraded findings |
| 1 | `operational_error` | I/O, permission or operational failure |
| 2 | `recovery_required` | Recoverable final WAL tail; no repair performed |
| 3 | `corrupt` | Missing/corrupt reachable data, authoritative corruption or unexpected namespace entries |
| 4 | `degraded` | Stale temporary file, invalid derived checkpoint/fallback, or unsupported directory sync capability |

The report includes current/reachable/physical/orphan counts, missing/corrupt objects, stale temporary count, unexpected entries, incomplete transactions, invalid checkpoint slots, image fallback and directory-sync capability.

## Exact-head CI evidence

Run [48877414020](https://github.com/ivanUri/kokob/actions/runs/48877414020), verified code tree `a7c08b6d5e3f1d453b5d1d161468f024969c2970` (current branch tree is identical):

| Job | Result |
|---|---|
| Ubuntu build | PASS |
| Ubuntu unit tests | PASS |
| Ubuntu POSIX cross-process lock | PASS |
| Ubuntu process-kill recovery | PASS |
| Ubuntu deterministic persistence-boundary matrix | PASS |
| macOS build/unit tests | PASS |
| macOS POSIX cross-process lock | PASS |
| Windows build/unit tests | PASS |
| Windows `LockFileEx` cross-process lock | PASS |

Process-kill evidence is not power-loss evidence. The crash matrix currently runs on Linux; macOS/Windows have build/unit and cross-process lock coverage.

## Explicit policies and limitations

1. **Reachability roots:** current catalog plus named snapshots in the committed snapshot registry. Superseded historical WAL references are not roots and do not promise historical object restoration.
2. **Orphans:** physical objects outside current roots are reported only. No automatic deletion or garbage collection is implemented.
3. **Windows durability:** file sync remains available, but directory metadata flush is unsupported. No full namespace power-loss durability claim is made on Windows.
4. **Read-only verification:** never repairs. A final torn/incomplete WAL tail is `recovery_required`; a writable open performs recovery.
5. **Power loss:** process-kill tests prove process-crash recovery only, not sudden power-loss behavior.

## P1 status

See final P1 batch entry below for coverage, limits, and unrun verification commands.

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

Tested tree: `80ec5be1418a6dcc1562a95864d36d3a8226353c` on macOS 15.3 arm64 with Zig 0.17.1. Architecture guard, root build/unit tests, ReleaseFast, native perf build, Zstd build/tests, C ABI link/runtime, BState build/tests, cross-process lock, portable process-crash recovery, A7 bundle/maintenance regression, native benchmark integrity and system restore/verify all passed. The system workload verified 64 files, 546,443 logical bytes, healthy verification, content-matching restore and ~29.9 MiB child peak RSS.

Linux-only persistence-boundary matrices were explicitly skipped on macOS and remain required for P0–P4 certification. Performance evidence is recorded in [`reports/performance/`](../reports/performance/); high host load, uncontrolled cache and missing macOS RSS samples prevent release-level throughput or memory claims. P1–P4 exit gates remain OPEN.

## Windows Phase 13 verification - 2026-12-13

The reusable Windows runner [`scripts/verify-windows.ps1`](../scripts/verify-windows.ps1) was executed on NTFS at commit `20bc28036af6602a6fbc9a522637ba28dac3159e`. It produced 25 PASS, 0 FAIL and 4 BLOCKED results. Core Debug/ReleaseFast/ReleaseSafe/unit tests, native BState tests, C ABI link/runtime, research tests, SDK examples, A7 maintenance, long-run smoke, filesystem Unicode/spaces/hardlink/restore, exclusive locking, process-reopen recovery and MCP stdio E2E passed.

The result is PARTIAL, not release certification: Zstd is absent, Windows directory sync makes verify degraded, the legacy Python system benchmark is obsolete, and OS-crash/power-loss evidence is not reproducible from a user-mode Windows test. See [`PHASE_13_WINDOWS_FULL_VERIFICATION.md`](../reports/verification/PHASE_13_WINDOWS_FULL_VERIFICATION.md), [`WINDOWS_KNOWN_ISSUES.md`](../reports/verification/WINDOWS_KNOWN_ISSUES.md) and the Windows performance/crash reports.

## Windows completion and optimization rerun - 2026-12-13

The native BState writer now reuses its WAL handle without changing commit,
flush, validation or directory-durability policy. On the same Windows
workload, 1,000 retained checkpoints improved from 47.992 s to 20.371 s
(57.5%). Exact historical reconstruction passed at 1,000, 5,000 and 10,000
checkpoints. The 25,000 run reached the existing Core version-journal limit
(32 MiB/65,536 events); the benchmark now fails fast above a conservative
20,000-checkpoint envelope rather than claiming unsupported 100,000 history.

SE13/SE14 research metadata reconstructed 100,000 objects with peak node
bytes of 8,014,640; both remain research-only. See
[`BSTATE_LONGRUN_SCALABILITY.md`](../reports/performance/BSTATE_LONGRUN_SCALABILITY.md),
[`METADATA_SCALABILITY.md`](../reports/performance/METADATA_SCALABILITY.md)
and [`RELEASE_READINESS.md`](../reports/RELEASE_READINESS.md).
