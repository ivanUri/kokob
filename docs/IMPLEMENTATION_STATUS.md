# KokoB Implementation Status

**Last updated:** 2026-12-11  
**Branch:** feature/p0-durable-storage-engine (PR #1)  
**Toolchain:** Zig 0.17.1  
**Latest CI:** PASS — commit `4bf99e5467e003c000095365ba98f244c596b8bd` (Zig version check, build, unit tests)  
**Purpose:** authoritative handoff log. Update this file in every implementation batch.

## Product principles
- General-purpose, embedded-first, versioned storage engine.
- Opaque payloads; logical objects, revisions, snapshots, transactions and content identities.
- No AI-agent, crawler, SQL, vector DB or web-archive specialization in the core.
- Learn engineering principles from TigerBeetle; do not clone its financial model, VSR or fixed-record workload.
- Correctness, deterministic recovery, bounded resources and fault testing before performance claims.

## Baseline before this batch
- Zig pinned to 0.17.1 in package and CI.
- v0.2 prototype CLI stores whole objects as SHA-256-addressed files.
- Working catalog is a mutable text manifest; snapshot is a copied manifest.
- Legacy Engine put/get/snapshot/restore still use this prototype path.
- Existing ingest reads whole input into memory (up to 1 GiB).
- P0 record codec v2 has 64-byte little-endian header, bounded payload, CRC32 and previous-frame SHA-256 link. It was not yet a durable log.

## Implemented in this batch (code added; CI verification pending)
### P0.2 Segment writer/reader
- [x] Append-only segment writer using Zig std.Io positional writes.
- [x] Writer obtains an exclusive advisory file lock.
- [x] Short writes handled by std.Io writePositionalAll.
- [x] Sequential frame scanner validates sequence, checksum and hash-chain.
- [x] Reader uses readPositionalAll and checks exact byte count.
- [x] Segment size capped at 64 MiB.
- [x] Torn final header/payload ignored only in recovery scan mode.
- [x] Writer becomes poisoned after a failed append and cannot continue.

### P0.3 Segment footer and sealing
- [x] Footer binds first/last sequence, record count and prior digest.
- [x] Footer is chained and synced before writer reports sealed.
- [x] Reader validates footer and rejects trailing data.
- [ ] Multi-segment global sequence/chain and segment catalog.

### P0.4 Transaction protocol
- [x] 16-byte transaction ID.
- [x] Begin, operation and commit record types.
- [x] Commit carries operation count and SHA-256 digest of operation payloads.
- [x] Commit record is synced before Builder.commit returns.
- [ ] Store-level serialized coordinator and public Engine API integration.
- [ ] Multi-segment transaction rollover behavior.

### P0.5 Recovery engine
- [x] Sequential record validation delegated to segment scanner.
- [x] Validates transaction ordering, IDs, operation count and digest.
- [x] Apply callback invoked only after a valid commit.
- [x] Incomplete trailing transaction ignored.
- [x] Corrupt complete records fail recovery rather than being skipped.
- [ ] Replay into live object/revision catalog.
- [ ] Multi-segment recovery and checkpoint suffix replay.

### P0.6 Checkpoint
- [x] Fixed 76-byte versioned checkpoint encoding.
- [x] CRC32 validation.
- [x] Two alternating checkpoint slots selected by generation.
- [x] Save syncs selected slot; load chooses highest valid generation.
- [ ] Verify checkpoint digest/sequence against actual log before trusting it.
- [ ] Integrate checkpoint into recovery and catalog publication.
- [ ] Directory metadata durability and platform-specific atomicity verification.

### P0.7 Fault simulator
- [x] In-memory volatile/durable backend.
- [x] Configurable short-write size.
- [x] Inject write failure after byte threshold.
- [x] Inject sync failure.
- [x] Simulated crash discards unsynced bytes.
- [x] Tests for short writes, failed sync and every truncated frame prefix.
- [ ] Run actual Segment Writer/Transaction/Recovery against a pluggable backend.
- [ ] Reproducible randomized fault seeds and failure trace.
- [ ] Fault matrix at every transaction and checkpoint durability boundary.

## Important limitations — do not claim P0 complete
1. New modules are not wired into existing Engine put/get/snapshot/restore.
2. Segment Writer creates a new segment; safe reopen/truncate-and-resume is not implemented.
3. Sequence starts at 1 per segment; multi-segment continuity is not implemented.
4. Recovery accepts one scanned segment and applies through a callback; it does not rebuild the current manifest/catalog.
5. Checkpoint is persisted in alternating slots but is not tied to validated log offsets or recovery.
6. Fault simulator is an in-memory model, not yet injected into actual file I/O.
7. No claim of power-loss durability across OS/filesystems until integration and crash/reopen tests pass.
8. Legacy manifest writes remain non-atomic and are not production-safe.

## P0 exit criteria
- [ ] Transactions visible all-or-nothing through public Engine API.
- [ ] Torn tail cannot expose partial operations.
- [ ] Acknowledged durable commit survives reopen under documented sync mode.
- [ ] Deterministic recovery from checkpoint + committed suffix across multiple segments.
- [ ] Corruption in committed prefix is reported.
- [ ] Fault injection exercises actual storage at every write/sync/commit/checkpoint boundary.
- [ ] Memory, segment, batch and replay limits explicit and tested.
- [ ] Existing CLI uses durable transactions rather than mutable manifest writes.
- [ ] Zig 0.17.1 CI build and tests pass.

## Next implementation order
1. Fix all CI errors from this branch; do not assume code compiles without Actions evidence.
2. Add tests for footer corruption, duplicate/out-of-order sequence, hash-chain mismatch and trailing bytes.
3. Add safe open/recover/truncate of uncommitted torn segment tails.
4. Add global sequence and previous-segment digest in segment headers/catalog.
5. Add multi-segment recovery.
6. Validate checkpoint against exact committed log prefix and replay suffix.
7. Inject fault backend beneath segment writer and transaction manager.
8. Wire durable transaction commit/recovery into Engine and replace manifest mutation only after end-to-end crash tests.

## Deferred
- FastCDC/fixed chunk benchmark, pack storage, content index, Zstandard, delta encoding.
- LSM/B+Tree selection, GC, compaction and read cache.
- Multi-writer MVCC, distributed replication, server and language bindings.
- Application-specific adapters.

## Handoff protocol
1. Read this file first.
2. Inspect latest main SHA, branch diff and CI result.
3. Read ARCHITECTURE.md, ROADMAP.md and ADRS.md before persistence changes.
4. Update this file with completed, incomplete, deferred and next actions.
5. Run exact Zig 0.17.1 CI.
6. Never mark a feature complete because code exists; require behavior tests.
