# KokoB Implementation Status

**Last updated:** 2026-12-12  
**Branch:** feature/p0-recovery-hardening (based on merged PR #2)  
**Toolchain:** Zig 0.17.1  
**Latest verified CI:** PASS — Zig 0.17.1 build, unit tests and Linux process-kill/reopen integration test on code commit 8aede2b6b0bbd4e540d0ec9a54245d74271125c8. Documentation-only sync pending.
**Purpose:** authoritative handoff log. Update this file in every implementation batch.

## Product principles
- General-purpose, embedded-first, versioned storage engine.
- Opaque payloads; logical objects, revisions, snapshots and content identities.
- No AI-agent, crawler, SQL, vector DB or web-archive specialization in the core.
- Learn engineering principles from TigerBeetle; do not clone its financial model, VSR or fixed-record workload.
- Correctness, deterministic recovery, bounded resources and fault testing before performance claims.

## Implemented in this batch

### Multi-segment log manager
- [x] Segment files use monotonically increasing names under \`segments/\`.
- [x] Global record sequence continues across segments.
- [x] SHA-256 chain continues from the prior segment footer digest.
- [x] Footer seals each full segment and binds sequence range, count and prior digest.
- [x] Transactions reserve their complete footprint and never cross segment boundaries.
- [x] Detects missing segment sequence gaps.
- [x] Recovery scans segments in order and rejects sequence/hash-chain corruption.
- [x] Reopens the last unsealed segment and resumes appending.
- [x] Truncates torn final frames and removes a complete but uncommitted transaction tail before accepting new writes.
- [x] A failed/partial write poisons the writer until reopen.

### Storage backend interface and fault injection
- [x] LogStore depends on a backend contract: \`readAll\`, \`create\`, \`writeAt\`, \`truncate\`, \`sync\`, \`acquireLock\`, \`releaseLock\`.
- [x] Filesystem backend implements the contract with Zig std.Io.
- [x] In-memory fault backend implements the same contract and is used by LogStore tests.
- [x] Actual LogStore tests exercise short writes, write failure, sync failure, crash and reopen.
- [x] Seeded deterministic write-failure matrix reproduces 64 transaction interruption points.
- [x] CI process-kill test terminates a real CLI process during a large object put, reopens the store and verifies committed data.
- [x] Filesystem backend holds a store-wide exclusive writer lock for the Engine lifetime.
- [x] Atomic file publication for checkpoint, catalog image, snapshots and immutable blobs.
- [x] POSIX parent-directory fsync after file/directory entry publication on Linux, macOS and FreeBSD.
- [ ] Windows directory metadata flush is not implemented; directory-sync errors are explicitly treated as unsupported there.

### Checkpoint and recovery integration
- [x] Engine writes alternating, versioned, CRC-protected checkpoint slots after durable commits.
- [x] Startup selects the highest valid checkpoint and verifies its sequence, record digest, committed transaction count and operation count against the WAL.
- [x] Invalid/stale checkpoint is ignored; full WAL replay remains authoritative.
- [x] Recovery replays committed records across all segments.
- [x] Versioned CRC-protected catalog checkpoint image stores committed catalog state and WAL anchor.
- [x] Startup validates image generation, sequence, transaction/operation counts and digest against the WAL checkpoint.
- [x] Valid image restores catalog state and applies only the committed WAL suffix; prefix frames are still scanned to validate global sequence/hash chain.
- [x] Missing, corrupt or stale image falls back to full WAL replay.

### Engine integration
- [x] \`putFile\` stores and syncs immutable blob content before WAL commit.
- [x] Put metadata mutation is a compact per-key WAL operation (key + content digest), not a full manifest rewrite; in-memory state is published only after Commit sync succeeds.
- [x] \`getFile\` resolves from recovered committed state.
- [x] Snapshot creation is a committed WAL operation; recovery recreates the snapshot file if it was missing after a crash.
- [x] Restore is a committed state replacement.
- [x] Legacy \`working.manifest\` is imported once when no committed WAL transactions exist; new writes no longer mutate it.
- [x] Engine close/reopen test verifies committed put, recovered catalog and blob readback.
- [ ] Legacy manifest is retained as read-only migration input; explicit migration-complete marker/retirement is not implemented.

## Important durability limitations — do not claim production-grade P0 complete
1. Directory entry durability is not yet verified with directory fsync on each supported OS/filesystem. Blob file contents and WAL/checkpoint files are synced, but power-loss guarantees depend on filesystem metadata semantics.
2. Checkpoint validates the committed log prefix but does not yet persist a catalog image or accelerate replay.
3. Only one writer is supported. Reader concurrency and snapshot isolation semantics are not implemented.
4. Transaction reservation currently models one operation payload for the Engine path. General multi-operation callers must reserve sufficient space or handle \`TransactionTooLarge\`; a public batch transaction API is not yet exposed.
5. Fault backend tests cover deterministic short writes, failed writes, failed sync, incomplete transaction recovery and crash/reopen. Randomized seeded fault schedules and bit-flip/reorder matrices remain.
6. Blob objects are synced before commit, but object directory metadata durability still needs platform-specific directory sync validation.
7. Legacy snapshots remain manifest files. Snapshot operation replay repairs missing files, but snapshot publication has not been tested against every filesystem crash point.
8. No claim of power-loss durability across all OS/filesystems until directory sync and real process-kill tests pass.

## P0 exit criteria
- [x] Transactions visible all-or-nothing through public Engine put/get path.
- [x] Torn tail and incomplete transaction cannot be replayed as committed.
- [x] Committed transaction survives Engine close/reopen test.
- [x] Global sequence and hash chain across multiple segments.
- [x] Corrupt complete records fail recovery.
- [x] Fault injection runs through the same LogStore implementation used by filesystem backend.
- [x] Checkpoint materialized-state image plus committed suffix replay.
- [ ] Directory metadata durability verified on Windows; POSIX directory fsync is implemented but still awaits CI.
- [x] Real process termination during object ingestion and reopen verification in Linux CI.
- [ ] Deterministic process termination at every WAL write/sync/commit/checkpoint boundary.
- [ ] General multi-operation transaction API with bounded batch limits.
- [ ] Cross-process lock contention test.
- [x] Full CI on implementation commit 8aede2b6b0bbd4e540d0ec9a54245d74271125c8 (build, unit tests, process-kill integration).

## Next implementation order
1. Wait for CI on the final PR head; fix every build/test regression.
2. Add directory fsync abstraction and verify supported platform semantics.
3. Add deterministic seeded fault schedule: truncate, bit flip, failed sync, failed write at every byte boundary.
4. Persist checkpoint catalog image and replay only the committed suffix after verifying its log anchor.
5. Add process-level crash/reopen tests, including child process termination.
6. Add public batch transaction API and transaction-size reservation.
7. Add cross-process writer lock test and reader visibility contract.
8. Only then mark local durability P0 complete.

## Deferred
- FastCDC/fixed chunk benchmark, pack storage, content index, Zstandard, delta encoding.
- LSM/B+Tree selection, GC, compaction and read cache.
- Multi-writer MVCC, distributed replication, server and language bindings.
- Application-specific adapters.

## Handoff protocol
1. Read this file first.
2. Inspect latest main SHA, PR head and CI result.
3. Read ARCHITECTURE.md, ROADMAP.md and ADRS.md before persistence changes.
4. Update this file with completed, incomplete, deferred and next actions.
5. Run exact Zig 0.17.1 CI.
6. Never mark a feature complete because code exists; require behavior tests.

## P0.3 recovery hardening — 2026-12-12
- Implemented rotation failure ownership fix and writer poisoning.
- Preserve last committed replay anchor when the final segment is empty.
- Reject checkpoint publication during active transactions or poisoned writer state.
- Fail closed on Engine catalog publication error after durable commit; reopen required.
- Added exhaustive transaction byte-cut fault test (289 cut positions); CI verification pending.
- Still pending: directory sync, checkpoint catalog image and suffix replay, process-kill tests, seeded mixed fault schedules, full integrity verification.


## P0.3 implementation batch — 2026-12-12

### Implemented in code; CI pending
- [x] POSIX directory fsync primitive using libc open + fsync + close; parent directory entries are synced after store directory creation, writer-lock creation, segment creation, immutable object publication and atomic file replacement.
- [x] Atomic publication via Zig std.Io.Dir.createFileAtomic for checkpoint slots, catalog checkpoint images, snapshot manifests and immutable content objects.
- [x] Versioned KOCI catalog image with bounded length, generation, WAL sequence, transaction/operation counts, SHA-256 anchor and CRC32.
- [x] Engine loads the catalog image only when every anchor field matches the independently validated WAL checkpoint. Otherwise it falls back to full replay.
- [x] Incremental recovery applies only transactions after the checkpoint anchor. It still scans all segment bytes to validate sequence/hash-chain integrity; this optimizes catalog replay, not total disk I/O.
- [x] Seeded deterministic fault injection and a 64-seed transaction write-failure matrix.
- [x] Process-kill integration script: kills a real CLI process during a large object ingest, reopens the store, verifies the stable committed object and checks any possibly committed interrupted object.
- [x] Full integrity verification now scans all segment hash chains, validates transaction commit digests, and verifies every object referenced by the catalog.

### Explicit platform and test limitations
- Directory fsync is implemented for Linux, macOS and FreeBSD. Windows directory metadata flush is not implemented in this batch; the code treats DirectorySyncUnsupported as a platform limitation rather than failing all writes. Therefore do not claim Windows power-loss durability.
- Process-kill CI currently covers Linux and object-ingest interruption. It does not yet kill at every WAL sync, commit, checkpoint rename and directory-fsync boundary.
- The seeded matrix currently injects deterministic write cutoffs. Seeded bit-flip, truncate, reorder and sync-failure schedules remain additional coverage.
- Incremental recovery still reads and validates the WAL prefix to establish the chain anchor. A future segment catalog/index may reduce prefix I/O without weakening verification.
- Current CI status is pending. No P0.3 completion claim or merge until the final head passes.
