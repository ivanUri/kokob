# BState

Experimental general-purpose state versioning system built on KokoB. The filesystem workspace adapter is the first implementation, not the product boundary. No dependency on Git, Codex or any agent. No new core format or database. Python 3.11+ CLI adapter, not a runtime binding.

Build KokoB from repository root with the pinned Zig toolchain, then use a dedicated store outside the workspace:

```sh
zig build
python3 bstate/bstate.py --bin ./zig-out/bin/kokob --store /tmp/bstate-demo checkpoint /path/to/workspace before
# Edit workspace while no capture is running.
python3 bstate/bstate.py --bin ./zig-out/bin/kokob --store /tmp/bstate-demo checkpoint /path/to/workspace after --base before
python3 bstate/bstate.py --bin ./zig-out/bin/kokob --store /tmp/bstate-demo diff before after
python3 bstate/bstate.py --bin ./zig-out/bin/kokob --store /tmp/bstate-demo list
python3 bstate/bstate.py --bin ./zig-out/bin/kokob --store /tmp/bstate-demo restore before /tmp/restored-before
```

Each checkpoint uses explicit snapshot membership including its manifest revision and every file revision. Unchanged files reuse revision IDs when --base is supplied. Deleted files are absent from the new manifest; old snapshots retain their revisions. Failed captures can leave committed revisions but do not publish a completed checkpoint unless snapshot creation succeeds. No automatic GC or in-place rollback.

## Limits and safety

- Dedicated store per workspace; only one BState process at a time. Capture only a trusted, quiescent workspace. No filesystem-wide atomic snapshot or adversarial symlink race protection.
- Regular file bytes only; excludes common caches, .git and .env patterns; not a complete secret filter or gitignore implementation. Empty directories, permissions, symlinks and timestamps are not preserved.
- Restore requires a fresh output directory and verifies SHA-256. Failed restore may leave partial output. Do not use as the sole backup.
- Per-file subprocess and WAL replay overhead; snapshot-set command-line size and engine limits bound workspace size. No scalability claims.
- Source implementation and integration tests authored, not executed. Integrated engine verification remains pending.

## Verification

```sh
cd bstate
KOKOB_BIN=/absolute/path/to/zig-out/bin/kokob python3 -m unittest -v
```

## Next

1. Verify real CLI roundtrip, empty tree, interrupted capture and corruption handling.
2. Add capture limits, explicit include/exclude rules, workspace identity and application lock.
3. Move capture to a single Zig SDK process, avoiding per-file CLI startup and argument limits.
4. Measure real workspace latency, storage reuse, memory and recovery.
5. Add guarded in-place rollback only after restore and conflict safety are verified; then agent hooks.

## BS1–BS8 code-first update

- BS1: CLI capture/rollback lock directory and workspace path binding sidecar. Stale locks require manual inspection; direct Python API bypasses lock. Store parent must exist.
- BS2: file glob exclusions and default 500-file/1 GiB capture bounds. Not a full gitignore parser or hard streaming byte cap.
- BS3: opt-in `(cd bstate && zig build)` native revision ingest helper; not yet connected to Python capture or snapshot publication.
- BS4: per-path revision history; existing checkpoint diff remains file-level, no textual patch.
- BS5: rollback preview compares expected after-state hashes with current files and rejects symlink paths.
- BS6: explicit --apply backs up current state and restores changed/deleted baseline files. Newly added files are reported for manual removal, never automatically deleted. Multi-file operation is not atomic; trusted quiescent workspace only. Not production-ready.
- BS7: session.py wraps an explicitly supplied agent command with before/after checkpoints; not native Codex hooks.
- BS8: session capture elapsed times only; full benchmark and storage metrics pending.

All changes unverified: no build, tests, CI inspection or benchmark execution. Do not use in-place apply on valuable data until verification. No core storage format change.

## Incremental batch update

- Optional native ingestion: build with `(cd bstate && zig build)`, pass `--native ./bstate/zig-out/bin/bstate-native` before the checkpoint subcommand. Changed files are staged and ingested in batches of 32. Manifest and snapshot publication still use CLI. Maximum 500 files; staging uses temporary disk.
- Rollback apply now writes a plan sidecar and copies agent-created files to a quarantine before unlinking the originals. This supersedes the earlier manual-removal behavior. Backup checkpoint remains available. No automatic resume, directory fsync guarantee, or multi-file atomicity; do not apply on valuable data before verification.
- `python3 bstate/benchmark.py --bin ./zig-out/bin/kokob --files 100 --rounds 3` measures incremental capture, revision reuse, store file bytes and restore time on a disposable synthetic workspace. Optional --native enables comparison. File bytes are not allocated disk blocks or write amplification. No results yet.

All new code remains unverified.


## Product direction (supersedes agent-specific roadmap)

BState manages named states of arbitrary application data. KokoB owns durable content and revision storage; BState owns state identity, lifecycle, references, comparison and restore orchestration. Adapters own source enumeration, capture consistency, metadata and restore semantics. Filesystem is the first adapter. Agent command wrapping is optional integration, not a core dependency.

### Proposed contracts (not implemented)
- State source: enumerate stable logical keys, read bounded payloads and opaque metadata, declare consistency capabilities.
- State manifest: versioned canonical mapping of logical keys to retained KokoB revisions; explicit membership and schema version.
- State sink: validate restore plan, stage payloads, verify integrity, publish with declared atomicity and recovery capabilities.
- References: named checkpoints, tags, branch heads and reference history; no mutable reference updates without explicit expected-head semantics.
- Comparison: generic added/deleted/modified entries; optional adapter-specific semantic diff and merge. Unknown merge conflicts fail closed.
- Sessions: generic before/after operation boundaries; command runner, application SDK and event integrations optional.

### Revised priorities
P0: generic adapter contracts, manifest validation, capture/restore recovery, native SDK publication, fault tests.
P1: filesystem fidelity, reference history, branch/tag semantics, generic diff and conflict handling, portable export/import.
P2: application/data adapters, optional command/agent integrations, workload benchmarks. Merge only with explicit adapter semantics and verified reference consistency.

Do not assume filesystem-wide atomic capture or restore, arbitrary binary merge, or database consistency without source-specific guarantees. Existing workspace implementation remains experimental and unverified.
