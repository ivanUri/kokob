# KokoB — Post-merge execution queue

Date: 2026-12-12. Branch: main.
Integrated code baseline: `721e915f292239c613f94d1a97407a1e20f8b227`.
Verified Git tree identity: `fab14dc7e160863ed0c4ce0a3a59bbcde2d82b19` equals P4 head `7edbb297de64e3c843eda7a88e48de14ae1d900f`.

## Integration
| Phase | PR | Merge SHA | Verification |
|---|---|---|---|
| P0 | #4 | a9b2050b49ae82dc34d7b69c98ea141bae300dc1 | Historical PASS only |
| P1 | #5 | b1316f0cfe5461198d8200539de826f57f2844be | OPEN |
| P2 | #6 | 14e5fcc4d0c54ef585d85ff66f33350db7c8e08e | OPEN |
| P3 | #7 | dfa62df7677a564d703ee44d2a3d90313715c94f | OPEN |
| P4 | #8 | 721e915f292239c613f94d1a97407a1e20f8b227 | OPEN; partial |

All P1–P4 commits retained. No CI inspection, build, test execution or benchmark in this session. Historical P0 feature branches are superseded development history, not part of the P1–P4 merge; no wholesale merge of divergent old implementations. Review individual missing changes only if needed. No branch deletion.

## A. Code-first now — add tests but defer executing them

These tasks can be authored using current source and contracts. Not a guarantee that they compile or are safe for production. Keep changes small and default durability/recovery unchanged. New writes to existing data formats require later verification.

| Order | Task | Source and acceptance criteria |
|---|---|---|
| A1 | P2 derived checkpoint candidate — implemented / UNVERIFIED | `checkpoint_image.zig` currently KOCI v2 stores catalog/registry only; `version_state.zig` provides KOVJ journal encode/decode; `engine.zig` replays P2 WAL. Write bounded, versioned codec for derived version projection, exact generation/sequence/digest anchor and corruption rejection. Shadow/opt-in only; do not trust image for default recovery until verified. Add v1/v2 compatibility, truncated image, divergent projection, suffix replay and missing image tests. Journal-only image saves WAL traversal at best, not reconstruction cost; do not claim O(1) startup. |
| A2 | Read-only Zig SDK completeness — implemented / UNVERIFIED | `src/kokob.zig` lacks public owned revision metadata/head records, snapshot member listing, namespace/object/tag enumeration, lookup of tags and bounded pagination. Provide deterministic order, explicit cursor/buffer lifetime, limits and error contract; no extra database. |
| A3 | Detailed comparison & restore previews — implemented / UNVERIFIED | Add snapshot diff item lists and read-only restore plan for full/selected snapshot, including affected object IDs and old/new heads. No state change; preserve existing restore semantics. |
| A4 | Format validation and compatibility documentation — implemented / UNVERIFIED | Add standalone format capability inspector, bounded header validation, supported-version matrix, malformed bundle cases, short-read and allocation-limit tests. Unknown format fail closed in new tooling. Do not claim new marker can retroactively block old executables that ignore it. Design actual writer compatibility barrier separately. |
| A5 | Resource & amplification counters — baseline implemented / UNVERIFIED | Instrument logical bytes, physical payload/metadata bytes, WAL bytes, sync/handle calls, checkpoint/replay work, cache counters, staging allocations where measurable. Per-session counters; do not equate logical counters with OS write amplification. No change to sync/hash policy. |
| A6 | SDK examples and pure helpers — implemented / UNVERIFIED | Domain-neutral file/tree manifest adapter, artifact/dataset example, Koko State example outside core, explicit stable paths and caller-supplied metadata. No automatic filesystem deletion or overwriting user's source tree. Document API ownership. |
| A7 | Benchmarks and fault coverage — harness implemented / UNVERIFIED | Extend scripts to compare sorted/hash index prototypes and single-file vs segmented synthetic layouts outside production path; add operation latency samples, replay scaling, peak RSS, import interruption and P3 maintenance failure tests. Test-only prototypes cannot select production architecture until measured. |
| A8 | Binding design and non-I/O C helpers — implemented / UNVERIFIED | Add documented error/status ABI, ownership/version negotiation, opaque handle API design and identity golden vectors. Full runtime/store handle implementation is gated by verified Zig Io and lifecycle contract. |

Next: A1–A8 code-first scopes are implemented or have harnesses; verification remains deferred. Default recovery activation remains gated. Do not reimplement existing SDK/cache/batch/WAL features. Keep no-test code-first tasks clearly UNVERIFIED.

## B. Requires verification before enabling or choosing implementation
| Task | Reason / prerequisite |
|---|---|
| Default version checkpoint recovery | Exact anchor, independent replay equivalence, corrupt/missing image fallback, suffix replay and crash boundary matrix. Derived image never authoritative; no WAL removal. |
| Old-reader compatibility barrier / format rollout | Verify actual historical binaries and upgrade/downgrade behavior, including old binaries skipping WAL prefix via checkpoint. No false retrofit promise. |
| Cross-pack consolidation / empty ordinal retirement | Requires durable layout-generation switch or equivalent; verify every intermediate crash state, roots and locators. Existing ordinal-preserving compaction remains only unverified baseline. |
| Age/count revision pruning, WAL truncation | Explicit retention semantics, pins/tags/snapshots reachability, backups, crash proof; no auto deletion. |
| Persistent maps, LSM, alternative layouts | Measure memory, staging, rebuild and I/O costs before choosing. Current maps and packs retained. |
| Independent transaction group commit / concurrent reader-writer MVCC | Needs durable acknowledgment semantics, failure outcomes, isolation and lock/platform evidence. |
| Full C store ABI / Rust / Node SDK | Confirm Zig SDK and Io lifecycle, allocator ownership, error mapping, ABI linking on target OS before integrating runtime bindings. |
| Production deployment | Integrated build, unit, platform lock, P0–P4 crash scripts, corruption/fault tests, benchmarks. Windows destructive maintenance remains unsupported. |

## C. Concentrated verification when requested
1. Pin exact integrated SHA and Zig 0.17.1 (confirm toolchain availability); run build/test, optional Zstd and C ABI build/link.
2. Run P0 deterministic fault and cross-process lock tests, P1 content/crash/codec tests, P2 graph/bundle/corruption, P3 GC/repair/migration crash, P4 batching/checkpoint/cache/replay tests. Run Linux process-kill scripts for P0–P4; platform matrix for builds/unit/locks.
3. Run P1/P4 benchmark harnesses plus replay, maintenance and index/layout experiments; record environment, throughput, per-operation latency, RSS, amplification and limitations.
4. Fix failures, rerun on exact changed SHA, certify each gate independently. Keep production GC/repair/migration disabled operationally until evidence exists.

## Resume rule
Read latest main and current docs first. Code-first means write tests with implementation, not skip correctness or invent success. No checking CI until user requests it. Never force push. No automatic deletion, relaxed fsync/checksum, silent format changes or new application-specific features in core. Historical status sections are audit records, not current instructions.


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
Inspect emits JSON; non-matched status exits nonzero. Creation is explicit only; no production use recommendation before validation. Tests are authored, not executed. A2–A8 were implemented in the later batch below.

## A2/A3 batch
Owned query records, ID-ordered pagination (max 1024, cursor fingerprint bound to entire journal and query), metadata lookup, tag resolution, detailed snapshot diff and restore preview. Page allocation is bounded by current P2 limits but currently gathers/sorts all matching rows; no O(page) memory claim. Preview is read-only, not an authorization token. Tests authored, not run.

## A4/A5 batch
Offline format and bundle inspector (bounded same-handle reads, canonical decoder dispatch, unknown format rejected); WAL frame inspection is local only, not global chain/transaction proof. Packed records without linked codec are structurally inspected but not content-verified. Bundle verifies referenced blobs only. Added backend I/O counters and staging/ingestion counters; attempted calls vs successful transferred bytes, not OS syscalls or measured write amplification. No sync policy change. Full content-path allocation/syscall instrumentation pending measurement.

## A6 batch
Pure path-to-key and canonical KOTM application manifest helpers, no source tree scanning or filesystem restore. Artifact/dataset example uses one atomic legacy batch with explicit source files; state example uses revision/snapshot/preview API. KOTM is an opaque application payload, not an engine retention graph: references in it do not create GC roots automatically. Examples and tests unrun.

## A7/A8 batch
Added isolated hash/sorted/LSM-run and single-file/segmented prototype benchmark; optional real CLI replay scaling and per-lookup latency distributions; malformed bundle, interrupted import and maintenance integrity-gate regression script. Added ABI feature negotiation, stable status names, hex formatting and snapshot ID helpers plus independent golden vectors. Runtime storage ABI remains design only. Refined packed accounting to avoid extra manifest reads and include version ingestion. No scripts/builds executed.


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


## Architectural guardrail for future work

Apply the normative [foundational architectural invariant](ARCHITECTURE.md#11-foundational-architectural-invariant) to every new core proposal. BState and other reference applications may expose storage limitations but do not set core priorities. Require independent storage-level justification, representative workloads, appropriate evidence and compatibility/durability analysis. Keep application semantics in adapters. This guardrail does not reorder existing tasks or waive verification gates.

## Architecture boundary implementation (AR1–AR6)

Code-first, unverified. AR1 static import guard and AR2 separate BState build implemented; run guard and validate Zig package manifest before declaring complete. AR3 version CLI mutations and point reads use SDK; listing paths still access engine internals, other CLI modules unchanged. AR4 additive identity helpers and owned revision alias; legacy aliases retained, no ABI stability claim. AR5 revision ingestion extracted; Engine still owns publication and WAL, further decomposition requires concrete coupling evidence. AR6 SDK test covers independent namespaces, opaque binary metadata, shared blob identity and reopen; not a physical dedup benchmark. No storage format change intended. Build, tests and CI not run. Continue with paginated CLI listings preserving output ordering, public ownership contracts and representative independent workloads; do not prioritize application-specific requirements.

## Performance engineering PE1–PE10 (code-first)

User system report at f075f59: 64 initial files, 491837 logical bytes, initial checkpoint 2.557s, restore 3.676s, 64 packs / 64 chunks, healthy verification. This is an application-level baseline, not a native throughput measurement.

- PE1 native SDK benchmark executable and Python driver implemented, unrun.
- PE2 source-confirmed per-blob Writer.finish seals chunk batch; multi-blob pack publication remains pending. Preserve pack durability before manifest and WAL publication.
- PE3 bounded distinct-key atomic revision batch implemented; failed ingestion may leave orphan content. Test failure paths before relying on it.
- PE4 single-handle verified export batch implemented; filesystem outputs are not atomic as a group.
- PE5 reopen timing mode implemented; includes process startup and all open work, not isolated WAL replay.
- PE6 batch publication reduces staging frequency; incremental projection remains pending, no new persistent index selected.
- PE7 cross-pack consolidation remains gated on recovery and crash verification; no automatic deletion.
- PE8 benchmark reports existing WAL and runtime counters; not OS write amplification or isolated fsync latency.
- PE9 configurable deterministic native workload (up to 1000 files and 1 GiB logical input); not yet executed, revision-intensive matrix pending.
- PE10 compression and CDC tuning pending measured comparison; raw/default policies unchanged.

Build: zig build perf -Doptimize=ReleaseFast. Run: python3 scripts/benchmark-native.py --files 64 --bytes 8192. Repeat with duplicate-percent 90 and larger bounded workloads. No build, tests, CI or benchmarks run for these changes.

### Shared pack follow-up
PE2 multi-blob ingestion now shares a bounded chunk batch (4096 blobs, 262144 aggregate manifest entries); all packs finish before manifest publication and WAL commit. Source rehash retained. PE10 explicit packed batch chunk/compression policies added, default unchanged. Regression test checks shared pack, duplicate identity and reopen. Code unverified; failure injection, rollover and batch atomicity tests remain required. PE6 incremental projection and PE7 consolidation remain gated; no old pack retirement. Benchmark and policy tuning not yet measured.

### PE7 consolidation estimate
Read-only authenticated canonical-live-record packing estimate exposed through SDK and separate native benchmark plan phase. Existing inventory requires contiguous pack ordinals; estimate is not an executable retirement plan. No pack deletion or format change. PE6 remains pending: staged projection already borrows immutable event bytes but clones maps; incremental publication must preserve allocation-free post-WAL adoption. No build/test/CI run.

## Verification update — 2026-12-12

Concentrated verification completed on `80ec5be1418a6dcc1562a95864d36d3a8226353c`: architecture guard, builds, unit tests, optional Zstd, C ABI, BState, lock/process recovery, A7 regressions, native performance paths and system restore/verify passed on macOS. The native duplicate workload observed 14 validation reuses and reduced new packed bytes from 131,888 to 16,528.

The Linux-only P0–P4 persistence crash matrices remain unexecuted on this host. Clean Linux measurements with RSS, scale, replay, amplification and full workload sizes are the next verification step; no PE1–PE10 performance gate is closed by the macOS smoke results. Detailed evidence is in [`reports/performance/`](../reports/performance/).

## SE1–SE10 research batch
- SE1 synthetic fixed-chunk and adjacent-blob delta model benchmark; actual Core baseline remains separate.
- SE2/SE3 arena-owned immutable radix trie prototype, 129 nodes per update; no reclamation, deletion, durable root or production integration.
- SE4 bounded prefix/suffix delta prototype; no serialized format.
- SE5/SE6 at most eight full-base candidates, compare estimated encoded cost against caller-provided full encoding cost; no Zstd integration.
- SE7/SE9 authenticated base and target, depth-one candidate policy; no persistent dependency graph, crash recovery or GC integration.
- SE8 pending: cross-pack generation and dependency-safe retirement must precede integration.
- SE10 optional actual Git gc/fsck corpus comparison; Restic/Borg and actual Core comparison pending.
Run `zig test src/research/persistent_map.zig`, `zig test src/research/delta.zig`, `python3 scripts/benchmark-se.py --git`. All new code unverified; no build/tests/benchmark run. No production format or durability changes. Do not activate prototypes until measured and verified.

### SE copy/insert follow-up
Experimental KOD1 wire codec uses bounded 32-byte aligned base block index, verified matches, copy/insert instructions, SHA256 base/target and bounded output. Adaptive policy compares actual wire size with raw and caller-supplied compressed cost; at most eight full candidates. Retention closure validates canonical inventory uniqueness and reachable depth-one dependencies; no physical deletion. No persistent similarity index, production codec registration, durable dependency graph, pack retirement or recovery integration yet. Tests authored, unrun. Run zig test src/research/delta_wire.zig and zig test src/research/delta_policy.zig. KOD1 is experimental and not a supported store format.

## Confirmed safety boundary — 2026-12-12

The current phase is governed by the following accepted decisions:

```json
{
  "checkpoint": "WAL authoritative; KOVC opt-in only",
  "pack_consolidation": "read-only planner; no pack retirement yet",
  "retention": "preserve-all; no revision pruning or WAL truncation yet",
  "c_abi": "stateless helpers for now; full runtime ABI deferred to SDK_ROADMAP.md",
  "linux_verification": "GitHub Actions Ubuntu Linux runner",
  "production_formats": "experimental formats disabled by default",
  "core_architecture": "embedded, domain-neutral, Zig-first"
}
```

These are phase safety limits, not permanent architecture limits. Prototypes may proceed outside Core with bounded tests and benchmarks. No prototype may become a production format, recovery source, GC root policy or destructive operation without a separate promotion decision and durability evidence.

## SE11–SE17 implementation queue

1. **SE11** — native Zig delta benchmark with deterministic version corpus and authenticated reconstruction.
2. **SE12** — raw/Zstd/fixed/gear CDC/delta comparison; report logical, unique, stored and encoded bytes separately.
3. **SE13** — persistent metadata reclamation prototype using explicit roots and arena generations; no Core deletion.
4. **SE14** — incremental metadata engine prototype with immutable roots and bounded update batches; no new on-disk authority.
5. **SE16** — bounded similarity-index prototype with deterministic candidate ranking and no production dependency.
6. **SE17** — dependency-graph prototype with depth/cycle/retention validation; no pack retirement.
7. **Recovery optimization** — measure and test derived replay/checkpoint work while keeping WAL authoritative and fallback conservative.
8. **Linux crash infrastructure** — add manual Ubuntu workflow dispatch; do not run it automatically in this phase.

Completed implementation batches must update this file with exact commit/test/benchmark evidence. Production integration remains disabled by default.

## Implementation update — 2026-12-12

- SE11/SE12: added standalone `zig build se-bench` (`zig-out/bin/kokob-se-bench`) and `scripts/benchmark-se12.py`. The native benchmark reports raw logical bytes, cumulative fixed/gear chunk payload, authenticated prefix delta and KOD1 wire delta, and verifies every reconstruction. The optional `--zstd` path delegates only to the existing production Zstd benchmark; no experimental format is enabled.
- SE13: added read-only explicit-root metadata reclamation planning in `src/research/metadata_reclaim.zig`, including duplicate/missing/cycle/limit validation. It performs no deletion.
- SE14: added immutable-root bounded update prototype in `src/research/incremental_metadata.zig`; old roots remain readable and failed duplicate batches publish nothing.
- SE16: added bounded deterministic block-fingerprint candidates in `src/research/similarity_index.zig`; indexed fingerprints are queried directly and the module has a hard candidate limit.
- SE17: added bounded dependency closure in `src/research/dependency_graph.zig` with shared-node deduplication, missing dependency, cycle and depth checks. It has no pack-retirement authority.
- Recovery: `replayAfterCheckpoint` now binary-searches the already validated record sequence to locate the suffix, while retaining complete WAL scanning and fallback replay.
- Linux verification: added `.github/workflows/linux-crash-matrix.yml`, `workflow_dispatch` only, using Ubuntu and Zig 0.17.1. It has not been run from this work session.

Local verification for this batch: the four SE13–SE17 modules each passed their two unit tests; `zig build se-bench` passed; the native SE12 smoke run passed with 64 KiB × 5 versions and all reconstructions verified; `zig build test` passed; macOS is not Linux crash evidence. The exact commit is recorded by Git history after push.
## SE verification and next implementation queue — 2026-12-12

User-supplied local JSON, tested commit and origin/main both `9413e41b2e5480bbd8c03342cfde0a84e5fd4d95`, macOS 15.3 arm64, Zig 0.17.1, 8 CPUs. 24/30 checks passed, zero failed, six Linux-only crash checks skipped. Architecture guard, root build/unit tests, Zstd, ReleaseFast, perf build, C ABI build/link/run, BState build and 2/2 tests, research modules 4/4, cross-process lock, portable process recovery and A7 bundle regression passed. This supersedes the earlier unrun status for these checks only; no production integration or Linux durability gate is closed.

| Native workload (524288 logical bytes) | 0% duplicate | 90% duplicate |
|---|---:|---:|
| Store bytes | 547504 | 71668 |
| New pack bytes | 527408 | 57728 |
| Ingest seconds | 0.024686 | 0.020912 |
| Reopen seconds | 0.002908 | 0.002876 |
| Export seconds | 0.022503 | 0.019822 |
| Plan seconds | 0.006425 | 0.003143 |
| Content validations / reuses | 64 / 0 | 7 / 57 |

Native ingest/export throughput: 20.25/22.22 MiB/s (unique), 23.91/25.22 MiB/s (duplicate). Duplicate store is 86.91% smaller than unique workload. Do not attribute timing improvements to SE prototypes; they are not integrated and cache/load conditions are uncontrolled.

System: 64 files, 24 directories, 546443 logical bytes; checkpoint 2.596772/0.408607/0.298982 s; restore 3.646356 s; verify 0.151936 s, healthy; final store 593276 bytes; child peak RSS 30965760 bytes (not native SDK RSS). P1 1 MiB ingest/restore 11.7043/16.0852 MiB/s, 2 MiB 13.3205/21.2840 MiB/s, max dedup ratio 1.9654; all healthy. P4 12 cases, 2 readers, best loose/packed ingest 271.0035/175.5453 objects/s, all healthy; maxima are not matched-case comparisons.

SE model: 30 versions, 7864320 logical bytes, fixed chunk unique payload 2162688 bytes, adjacent blob delta model 267364 bytes, elapsed 0.464364 s. Model savings 96.60% versus full copies and 87.64% versus fixed chunk payload. This is Python adjacent-version modeling, not measured Zig KOD1 or physical Core store size. It permits adjacent delta dependencies unlike the depth-one full-base policy; excludes full physical overhead. No Git/Restic/Borg comparison result supplied.

### Active queue (SE11–SE20)

All items below are pending; research unit tests passing does not close integration gates.

| ID | Priority | Deliverable and acceptance gate |
|---|---|---|
| SE11 | P0 | Native Zig KOD1 benchmark: actual encoded bytes, encode/decode latency, throughput, peak RSS, verified reconstruction, full-base retention cost and random-read amplification. Deterministic sparse edits, insert/delete, unrelated and repetitive data. |
| SE12 | P0 | Matched corpus Raw/Zstd/CDC/Delta comparison; count physical overhead and retained bases, report median/tail timings and memory; reject delta when net benefit is absent. |
| SE13 | P0 | Persistent metadata prototype deletion, node reclamation and bounded memory; test old-root isolation, allocation failure, randomized reference-map equivalence. Compare with incremental hash-map overlay before selecting production structure. |
| SE14 | P0 | Incremental metadata integration (PE6): avoid whole-map clone; preserve pre-WAL validation, allocation-free post-WAL publication, failure atomicity and replay equivalence. No unverified checkpoint authority. |
| SE15 | P1 | Experimental versioned delta pack format behind explicit opt-in; stable logical SHA256 identity, bounded decoding, full-base-only dependency, reject unsupported/corrupt records. Gate on SE11/12 evidence. |
| SE16 | P1 | Bounded persistent/rebuildable similarity index; deterministic candidate limits, verify matches, benchmark search cost and false candidates. |
| SE17 | P1 | Durable dependency tracking derived from authenticated records; verify missing bases, cycles and depth; ensure base durability before dependent publication. |
| SE18 | P1 | Dependency-aware GC and consolidation (SE8/PE7): retention closure, generation publication, crash-safe retirement, reader safety; no deletion before verification. |
| SE19 | P1 | Linux delta persistence crash/fault matrix and corruption tests at publication boundaries; compare recovery with reference model; keep existing P0–P4 crash gates open until executed. |
| SE20 | P1 | Actual matched-workload KokoB/Git/Restic/Borg comparison (SE10), verify restored bytes, measure total repository size, CPU/RSS and latency; disclose unavailable tools and differing semantics. |

Execution order: SE11/12 and SE13 can proceed independently; SE14 depends on metadata design evidence; SE15–19 remain experimental until format, dependency and crash gates pass. SE20 may collect baselines early but final comparison requires integrated verified Core. Continue PE5/PE6 recovery and metadata work and Linux verification in parallel where independent. Do not weaken checksums, fsync or recovery semantics, introduce application-specific Core behavior, or claim performance gains from model results. Record actual implementation and verification separately.

## Phase 0 current baseline — 2026-12-13

## Full Zig migration batch — 2026-12-13

The migration target is the entire project surface, not only two integration
files. This batch adds native Zig replacements for the remaining BState
runtime entrypoints:

- bstate/src/filesystem.zig now supports verified base-manifest revision
  reuse while retaining the existing WAL-authoritative publication path.
- bstate/src/mcp.zig provides the v0.3.0-zig stdio MCP server with the same
  four explicit tools, safety annotations and fail-closed JSON-RPC behavior.
- bstate/src/session.zig and bstate/src/codex.zig replace the Python
  session/Codex runtime path with direct argv execution and durable
  before/after checkpoints.
- bstate/src/benchmark.zig provides a deterministic native checkpoint,
  revision-reuse and restore benchmark.
- docs/ZIG_MIGRATION.md records the remaining port and deletion gates.

Native smoke evidence on macOS with Zig 0.17.1: zig build passed; MCP
initialize/status/checkpoint-before/checkpoint-after/diff passed; session and
Codex-wrapper disposable mutations passed; native benchmark passed with
8 files × 256 bytes × 3 rounds and 7/8 revision reuse in changed rounds.
This was an implementation batch, not completion certification: repository
verification scripts and Linux crash evidence remain separate.

## BState Python removal batch — 2026-12-13

All Python files under bstate were removed after the native parity path passed:
runtime helpers, MCP, session/Codex wrappers, benchmark and the former
unittest modules. The native BState suite now includes checkpoint base-reuse,
diff classification and fresh-restore coverage. scripts/verify-all.py no
longer invokes a Python BState test suite; it uses the native build/test gate.

The remaining Python files are repository-level benchmark and verification
drivers under scripts/. Their migration is independent of the BState runtime
and is the next deletion batch.

Follow-up in the same migration: root now exposes native
"zig build architecture" and "zig build verify" steps. The native verifier
ran 8/8 checks PASS on macOS with Zig 0.17.1 and emitted
"/tmp/kokob-zig-verify.json"; Linux crash matrix remained not-run by policy.

## SE13/SE14 metadata research batch — 2026-12-13

Implemented and pushed in `1f4404cbf695a2d9da9b19b3cbfb8095ce0e8756`:

- `src/research/metadata_reclamation.zig` is a research-only persistent binary metadata tree with explicit root ownership, reference-counted node reclamation, duplicate-batch rejection, old-root isolation, randomized reference-map checks and allocation-failure rollback coverage.
- `examples/metadata_research_benchmark.zig` compares a full-map clone model with the reclaiming prototype. It reports cumulative clone work, node counts/bytes, reconstruction status and elapsed time. It has no WAL, checkpoint or Core integration authority.
- `zig build metadata-research-bench` builds the benchmark; `scripts/verify-all.py` runs its unit test and includes it in benchmark profiles.

Local evidence on macOS 15.3 arm64, Zig 0.17.1, ReleaseFast:

| Objects | Clone-model bytes | Prototype peak node bytes | Clone seconds | Prototype seconds | Reconstruction |
|---:|---:|---:|---:|---:|---|
| 1,000 | 57,344 | 94,720 | 0.000247 | 0.012430 | PASS |
| 10,000 | 6,309,888 | 814,680 | 0.010992 | 0.058037 | PASS |
| 100,000 | 625,399,808 | 8,014,640 | 0.553284 | 0.458004 | PASS |

The clone-model byte count is cumulative staging work, not OS write amplification; prototype node bytes exclude allocator overhead. The result supports continued research but does not authorize Core integration. Production Core remains WAL-authoritative and unchanged. Linux crash verification remains pending on the manual Ubuntu workflow.

Verification at the same commit: `python3 scripts/verify-all.py --profile correctness --output /tmp/kokob-verify-se13.json` returned PASS with 14/14 cases, including architecture guard, Core debug/release/unit, Zstd, SE13–SE17, the new reclamation test, BState native build/tests and BState Python tests. The four new reclamation tests include allocation-failure coverage and all passed.

The current head `3f8662a` was rerun on macOS 15.3 arm64. Core, BState, research prototypes, examples, C stateless helpers and local benchmark/regression harnesses passed. The result is **PARTIAL** because all Linux persistence-boundary and crash scripts returned their documented skip code 77 on macOS. The manual Ubuntu workflow remains the required path for those gates. See [`reports/verification/PHASE_00_BASELINE.md`](../reports/verification/PHASE_00_BASELINE.md) and [`PHASE_00_BASELINE.json`](../reports/verification/PHASE_00_BASELINE.json).

This evidence does not promote SE11–SE17 into Core, change WAL authority, enable KOVC recovery, retire packs, prune revisions, truncate WAL or expand the C ABI.

## Research hardening batch — 2026-12-13

Commit `018df84bff34a0b162a508af7c77dfa079174aa0` hardens the independent
SE13/SE14/SE16/SE17 prototypes. It adds bounded reference-map/reclamation tests,
tombstone snapshot isolation, exact-byte similarity verification with
false-positive rejection, and dependency missing/depth tests. It also moves
SE14 version publication after root-list append so an allocation failure cannot
publish a phantom version. Full Core tests, filtered prototype tests, ReleaseFast,
Zstd tests, architecture guard, native SE smoke and BState native tests passed.
See [`PHASE_01_RESEARCH_HARDENING.md`](../reports/verification/PHASE_01_RESEARCH_HARDENING.md).

The prototypes remain outside production imports and do not change the accepted
WAL/KOVC, retention, pack, C ABI or experimental-format safety boundaries.

## BState native parity batch — 2026-12-13

Commit `e72e753d6bad9ba061154cf4a989bff4d35991` fixed repeated native BState
opens: the first open creates the `bstate` namespace and later opens reuse its
deterministic ID. Native checkpoint/list/inspect/fresh-restore with independent
SHA-256 comparison passed, as did the 32-file/two-round native-helper benchmark
(31/32 revision reuse in round two), BState Zig tests and Python 8/8 tests with
`KOKOB_BIN`. See [`PHASE_02_BSTATE_NATIVE.md`](../reports/verification/PHASE_02_BSTATE_NATIVE.md).

Native session lifecycle, mount crash verification, filesystem fidelity and
Linux durability remain pending; no claim of full BState completion is made.

## BATCH 1 metadata staging audit — 2026-12-13

Commit `a6d9089` adds an isolated `kokob-metadata-bench` target and
`scripts/benchmark-metadata.py`. The benchmark uses the public `Store.putBatch`
path, unique metadata keys and batch size 1024; it does not alter Core
publication or enable the research prototypes.

The 1k/10k/100k cases all reconstructed and verified healthy. Wall time/RSS
were 1.216 s/11.9 MiB, 16.954 s/108.1 MiB and 598.364 s/922.4 MiB. The 100k
case accumulated 388,332,010 catalog-stage bytes over 98 clones. This is a
correctness **PASS** for the benchmark but a production optimization
**PARTIAL/BLOCKED** result: whole-map metadata staging is too expensive at
100k objects. Keep SE14 and any incremental metadata implementation outside
Core until randomized equivalence, failure atomicity, allocation-failure,
reopen/replay and performance evidence are complete. See
[`PHASE_03_METADATA_AUDIT.md`](../reports/verification/PHASE_03_METADATA_AUDIT.md)
and its JSON report.

## BATCH 6 SE11/SE12 efficiency evidence — 2026-12-13

The native 256 KiB/31-version corpus reconstructed all prefix and wire deltas:
raw 8,126,464 bytes, fixed CDC 2,228,224, gear CDC 4,097,165, prefix delta
5,400 and wire delta 6,307. The optional Zstd path also verified healthy
(Zstd 1.5.6), but its 1 MiB workload is not byte-for-byte matched to the native
corpus. Therefore the batch is **PARTIAL** evidence, not a format winner; all
experimental formats remain disabled in Core. See
[`PHASE_06_SE11_SE12.md`](../reports/verification/PHASE_06_SE11_SE12.md)
and its JSON report.

## BATCH 0 current HEAD baseline — 2026-12-13

HEAD `f899dd8` was rerun after the previous batches. Core debug/ReleaseFast/unit,
Zstd, research filters, stateless C ABI link/runtime, BState native/Python tests,
native and system benchmarks, A7 regression, lock and process-crash checks passed
within the macOS resource envelope. The default BState Python run remains 7/8
with one intentional `KOKOB_BIN` skip; the binary-enabled run is 8/8.

The result is **PARTIAL**: Linux persistence/crash scripts correctly returned
exit 77 on macOS, and no power-loss or Windows exact-head evidence exists. See
[`PHASE_00_HEAD_BASELINE.md`](../reports/verification/PHASE_00_HEAD_BASELINE.md)
and its JSON report. Continue with independent BState P0 and metadata/recovery
work; do not promote experimental formats or close durability gates.

## BATCH 3 BState session lifecycle — 2026-12-13

Commit `66cc8bb` classifies child command outcomes as `completed`,
`command-failed` or `command-interrupted` and records the signal interruption
in the session journal before the after-checkpoint publication. New public-CLI
tests cover success, exit 7 failure and SIGTERM interruption; BState Python
discovery passed 11/11 with `KOKOB_BIN`. See
[`PHASE_04_BSTATE_SESSION.md`](../reports/verification/PHASE_04_BSTATE_SESSION.md)
and its JSON report.

This is local lifecycle evidence only. Native mount lifecycle, crash recovery,
filesystem fidelity and Linux durability remain pending; no external side
effect or power-loss claim is made.

## BATCH 4 recovery fault matrix — 2026-12-13

The deterministic Core fault filter and recovery/rollback/journal filters pass;
BState native build/tests and Python lifecycle/recovery discovery pass 11/11.
The native rollback prototype retains phase-journal ordering and rejects
conflicting recovery evidence. This is simulated-fault evidence only: Linux
process-kill, native rollback crash recovery and sudden power-loss durability
remain BLOCKED/NOT_RUN on macOS. See
[`PHASE_05_RECOVERY_FAULT_MATRIX.md`](../reports/verification/PHASE_05_RECOVERY_FAULT_MATRIX.md)
and its JSON report.

## BATCH 0 verification infrastructure — 2026-12-13

Commit `2c61ef4` adds `scripts/verify-all.py` with `quick`, `correctness`,
`integration`, `benchmark` and `full` profiles. The runner records commit,
worktree state, environment resources, tool versions, command output, exit code,
duration and test summaries in JSON. Runner unit tests pass 5/5. The current
HEAD passes 7/7 quick cases, 13/13 correctness cases and 23/23 benchmark smoke
cases. Exit code 77 is retained as BLOCKED. See
[`PHASE_07_VERIFICATION_RUNNER.md`](../reports/verification/PHASE_07_VERIFICATION_RUNNER.md)
and its JSON report.

## SE14 verification hardening — 2026-12-13

Commit `98f7c24` adds allocation-failure rollback coverage to the immutable
incremental metadata prototype and fixes direct Zig test execution for all
research modules. The previous runner used root-test filters even though the
research modules were not imported by the root test; that could produce a
false PASS with zero research tests executed. The runner now invokes
`zig test src/research/<module>.zig` directly. Direct results: metadata
reclamation 3/3, incremental metadata 5/5 (including all injected allocation
failures), similarity index 3/3, dependency graph 3/3, and the new SE13
reclamation engine 4/4. The full correctness profile passed 14/14 on macOS.

This is verification and prototype evidence only. No SE14 design is enabled in
Core; `Engine.commitOperations` still uses the existing WAL-authoritative
publication path.

## Verification profile after SE14 hardening — 2026-12-13

At commit `503ae6a7dbb4fe13fbe03b74586552834d2ddbf1`, the benchmark profile
returned **PASS 25/25** with no failed or blocked cases. It included direct
tests for all five research modules, Core debug/ReleaseFast/Zstd builds and
tests, C ABI link/runtime, BState native/Python tests, A7 regression, native
benchmarks, system benchmark, public Store metadata benchmark, the new
metadata research benchmark and SE smoke. The JSON evidence is
[`PHASE_09_SE14_BENCHMARK_PROFILE.json`](../reports/verification/PHASE_09_SE14_BENCHMARK_PROFILE.json).

This remains macOS verification. It does not close Linux crash, power-loss,
replay-equivalence or production metadata-integration gates.

## SE16/SE17 deterministic research hardening — 2026-12-13

Commit `a4c8497` makes the bounded similarity prototype select and return
top-k candidates using a stable digest/offset/fingerprint ordering while
keeping the candidate memory bound at eight. It also canonicalizes dependency
closure output by digest, so record and root input order cannot change the
reported closure. Both remain read-only research structures with no production
identity, retention or pack-retirement authority.

Direct tests passed 4/4 for similarity and 4/4 for dependency graph. The full
correctness profile at this commit passed 14/14 on macOS. Linux crash and
production-format gates remain unchanged.

## Codex CLI integration trial — 2026-12-13

The BState wrapper in `bstate/codex.py` now runs the installed Codex CLI
through the existing durable session wrapper. It creates before/after
checkpoints, records the session journal and prints the workspace diff without
shell interpolation. An empty pre-created store directory is now initialized
correctly; non-empty uninitialized stores still fail closed.

The integration was tested with Codex CLI `0.177.3` in a disposable workspace
using `codex exec --sandbox read-only --ephemeral --json`. Codex returned
`CODEX_BSTATE_OK`, BState returned exit code 0, both checkpoints completed and
the diff was empty. BState tests passed 12/12 with `KOKOB_BIN`, and the
architecture guard reported zero violations. Global Codex configuration was
not modified. Details: [`PHASE_11_CODEX_BSTATE_INTEGRATION.md`](../reports/verification/PHASE_11_CODEX_BSTATE_INTEGRATION.md).

## Codex BState MCP profile — 2026-12-13

Added `bstate/mcp_server.py` and registered it in the local-only profile
`/Users/huydev/.codex/kokob.config.toml` as `bstate`. The server exposes only
explicit `bstate_status`, `bstate_checkpoint`, `bstate_diff` and
`bstate_verify` tools. Manual
JSON-RPC handshake, `codex --profile kokob mcp list/get`, and a real Codex
non-interactive call all passed. Codex called `bstate_status` on the disposable
trial store, received `initialized=true`, and returned `BSTATE_MCP_OK`.

The profile is not part of the repository because it contains this machine's
absolute paths. Global Codex config remains unchanged. MCP approval is
required by Codex; `--approve-for-me` was used only with the disposable
workspace. `approval_policy="never"` correctly rejected the MCP call.
See [`PHASE_12_CODEX_BSTATE_MCP.md`](../reports/verification/PHASE_12_CODEX_BSTATE_MCP.md).

The MCP server is now v0.2.0: it adds read-only `bstate_verify`, explicit
argument allowlists, tool safety annotations, JSON-RPC notification handling
and invalid-request fail-closed responses. Full MCP E2E passed through
initialize, status, checkpoint-before, checkpoint-after, diff and verify; the
diff reported `state.txt` as modified and verify returned `healthy` with exit
code 0. BState tests passed 16/16.

## Incremental metadata and long-running durability batch — 2026-12-13

The next implementation gate follows the agreed order: reduce metadata clone
cost, exercise thousands of BState checkpoints with exact rollback, then use
the manual Linux crash matrix before any production storage-format expansion.

- SE14 now wraps the existing SE13 persistent reclamation tree instead of
  maintaining an unbounded parent-overlay lookup chain. It supports immutable
  roots, bounded update batches, tombstones, explicit release, old-root
  isolation and allocation-failure rollback. This is still research-only and
  is not imported by Core.
- `kokob-metadata-research-bench` now reports baseline clone work alongside
  SE13 and SE14 node/time/reconstruction results.
- `bstate-longrun` retains every checkpoint, performs deterministic mutations,
  restores historical checkpoints into fresh directories and compares every
  restored byte against the reference state. The Core now compacts materialized
  version state into a WAL-authoritative projection; 25,000 checkpoints pass
  with process reopen verification. 50,000/100,000 histories remain unmeasured.
- `.github/workflows/linux-crash-matrix.yml` remains `workflow_dispatch` only
  and now includes a 1,000-checkpoint BState long-run gate before the crash
  scripts. It has not been executed from macOS.

Local evidence on macOS with Zig 0.17.1: direct SE14 tests 5/5 and the
underlying reclamation tests 4/4 passed; the correctness profile passed 13/13
and the native verifier passed 9/9. The 2,000-object ReleaseFast metadata
benchmark reconstructed both models successfully; SE13/SE14 each peaked at
4,368 nodes (174,720 node bytes), with 0.022598/0.017402 seconds respectively.
The BState long-run benchmark reconstructed all bytes at 1,000 checkpoints in
20.852 seconds and at 5,000 checkpoints in 204.265 seconds; each verified 10
historical rollbacks. The Linux workflow remains unexecuted and is the required
durability evidence before production-format expansion. No WAL authority,
retention policy, production format, or Core integration changed.

## Windows Phase 13 follow-up - 2026-12-13

Windows verification is repeatable but remains partial. Before merging this hardening branch to `main`, install/provide Zstd, run the Linux crash matrix, and decide whether Windows directory synchronization can be implemented or must remain an explicit degraded durability mode. Investigate the slow 100 MiB `put-fixed` small-object tail with a timeout-bounded benchmark.

Do not treat process termination as power-loss evidence. Add a native Windows fault-injection strategy for WAL/pack publication and a privileged symlink/junction job if those semantics are required. Replace or port the obsolete Python system benchmark to the native BState API. Keep the Codex MCP profile machine-local and scoped; no global configuration or Desktop hook was changed by this verification.

## Windows optimization follow-up - 2026-12-13

The first measured optimization is complete: BState reuses its WAL handle and
retains the same durability policy. Continue profiling Core publication/WAL
flush cost before attempting larger changes. The current Core version journal
envelope blocks 25k+ BState checkpoints, so long-history support needs a
segmented journal/checkpoint design with independent replay and crash evidence;
do not increase the limit alone.

Remaining release work is Zstd provisioning, Windows directory-sync semantics,
native WAL/pack fault injection, a native replacement for the obsolete Python
system benchmark, and authenticated Codex CLI credentials for a real Windows
cloud trial. No production readiness claim is made until those gates are
closed.
