# KokoB Implementation Status

**Last updated:** 2026-12-11  
**Branch:** `main`  
**Toolchain:** Zig 0.17.1  
**Latest verified CI:** PASS — commit `0176add900ff256d31d61414e8bff504962a1eed` (version check, build, unit tests)  
**Purpose:** Durable handoff record. Update this file in every implementation batch so work can resume without relying on chat history.

## Product and engineering principles

- KokoB is a general-purpose, embedded-first, versioned storage engine.
- It stores opaque bytes and relationships between objects, revisions, snapshots and content.
- It is not specialized for AI agents, crawlers, web archives, SQL or vector search.
- Learn engineering principles from TigerBeetle; do not clone its financial data model, VSR replication, fixed-record workload or implementation wholesale.
- Correctness, deterministic recovery, explicit resource limits and fault testing precede performance claims.

## Repository baseline

- Zig pinned to 0.17.1 in `build.zig.zon` and CI.
- CI runs exact version check, `zig build` and `zig build test`.
- Current prototype v0.2.0 has CLI, whole-payload SHA-256 object storage, mutable text working manifest, named manifest snapshots, restore, get and basic verify.
- Existing prototype is not production-safe: manifest writes are direct/non-atomic; no WAL, transaction, recovery, cross-process lock, pack/chunk storage or GC.
- Existing object ingest currently reads the whole file into memory (up to 1 GiB); this is not the target streaming design.
- The old 32-byte record header codec was not persisted as the store format. P0 introduces a new versioned codec; no compatibility with persisted v1 record files is required because v1 was not an adopted on-disk format.

## Work completed in this batch

### P0.1 — Versioned record framing

- [x] Upgrade record format codec to version 2.
- [x] Fixed 64-byte little-endian header.
- [x] Magic, version, record type, flags, sequence, payload length, CRC32 and previous-record SHA-256 digest.
- [x] Bounded payload length (64 MiB).
- [x] Complete-frame encoder.
- [x] Frame decoder validates version, type, size, exact payload length, checksum, expected sequence and previous digest.
- [x] SHA-256 digest over encoded header + payload for chaining.
- [x] Unit tests for round-trip, chaining, corruption, wrong sequence, truncated input and unsupported version.

**Important:** This is a codec, not yet a durable segment writer, transaction log or crash-recovery implementation. CRC32 detects accidental payload corruption; SHA-256 chain binds record order. Neither provides authentication.

## P0 remaining

### P0.2 — Segment I/O
- [ ] Append-only segment writer using Zig 0.17.1 `std.Io`.
- [ ] Reader that scans complete frames sequentially.
- [ ] Correct handling of short reads/writes.
- [ ] Segment footer/seal with sequence range and final digest.
- [ ] Sync/durability API and explicit semantics.
- [ ] No unbounded buffering.

### P0.3 — Transaction protocol
- [ ] Define transaction ID and record payload schemas.
- [ ] Begin / operation / commit records.
- [ ] Commit includes operation count and transaction digest.
- [ ] One serialized commit coordinator.
- [ ] Incomplete trailing transaction is never visible.
- [ ] Define transaction visibility and sync order in ADR.

### P0.4 — Recovery and checkpoint
- [ ] Scan and validate segment chain.
- [ ] Distinguish recoverable torn tail from corruption in committed prefix.
- [ ] Replay committed transactions deterministically.
- [ ] Atomic checkpoint publication.
- [ ] Resume from last valid checkpoint + committed suffix.
- [ ] Idempotence and deterministic replay tests.

### P0.5 — Deterministic fault simulator
- [ ] Controllable storage backend used by real segment/transaction/recovery code.
- [ ] Inject short writes, write failures, sync failures, truncation, bit flips and interruption at each durability boundary.
- [ ] Reproducible seed and failure trace.
- [ ] Assert no partial transaction becomes visible and no acknowledged durable commit is lost under the selected durability mode.

### P0.6 — Store integration and safety
- [ ] Replace mutable working-manifest writes with transactionally published catalog state.
- [ ] Single-writer cross-process lock.
- [ ] Multiple-reader committed-state semantics.
- [ ] Full integrity verification.
- [ ] End-to-end tests and crash/reopen tests.

## P0 exit criteria

P0 is not complete until all are true:

1. A transaction is visible entirely or not at all.
2. A crash/torn tail cannot expose partial operations.
3. A committed transaction survives reopen according to the selected sync mode.
4. Recovery is deterministic for the same valid log/checkpoint bytes.
5. Corruption in a committed prefix is reported, not silently skipped.
6. Fault injection covers every write/sync/commit/checkpoint boundary.
7. Resource use is bounded and tested.
8. Existing CLI workflows use the durable engine, not the legacy mutable manifest path.
9. Zig 0.17.1 CI build and tests pass.

## P0 next action

Implement P0.2: segment writer/reader on top of `core/format.zig`. First inspect Zig 0.17.1 `std.Io` file APIs and implement small, explicit read/write loops. Do not guess old Zig 0.15 APIs. Keep the codec independent of filesystem I/O so it remains easy to test.

## Not started / explicitly deferred

- Chunking (FastCDC vs fixed-size benchmark).
- Pack storage and content index.
- Compression (Zstandard).
- Delta encoding.
- LSM/B+Tree selection.
- Garbage collection and compaction.
- Multi-writer MVCC.
- Replication/distributed consensus.
- Optional server and language bindings.
- Application-specific adapters.

## Handoff checklist for every future session

1. Read this file first.
2. Check current `main` SHA and CI status.
3. Inspect uncommitted/current source before editing.
4. Update this file with completed, incomplete, deferred and next actions.
5. Run Zig 0.17.1 build and tests through CI.
6. Never mark an item complete solely because code exists; require tests proving behavior.
