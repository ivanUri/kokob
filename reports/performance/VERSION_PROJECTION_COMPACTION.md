# Version projection compaction

Implementation commit: `bac1498de0e3330a85152dbab739c6c6273e909d`

Core now materializes long version histories into a bounded `KOVP` projection
written as an ordinary WAL import record. The WAL remains authoritative: the
projection is replayable, carries the global revision ordinal, and is replaced
only after the normal durable commit path succeeds. Legacy `KOVJ` journals are
still readable.

The implementation also prevents importing a version bundle into a state that
is non-empty only because its event suffix was compacted. This avoids treating
an already-materialized state as an empty journal.

## Windows evidence

Host: Windows 10 Pro 19045, NTFS, ReleaseFast, 8 files x 256 bytes, deterministic
mutations, fresh restore and byte comparison at each sampled rollback.

| Checkpoints | Elapsed | Rollback checks | p50 / p95 / p99 | Reconstructed |
|---:|---:|---:|---:|---|
| 10,000 | 236.784 s | 10 | 22.97 / 29.58 / 32.58 ms | yes |
| 25,000 | 706.753 s | 10 | 28.49 / 35.56 / 41.19 ms | yes |

The 25,000-checkpoint store was reopened with a new BState process and listed
25,000 snapshots successfully. This confirms that the projection preserves
revision identity across process reopen, not only in-memory replay.

This is a correctness and scalability milestone, not a production durability
certificate. 50,000/100,000 checkpoint workloads, native WAL/pack fault
injection, physical power-loss behavior and migration/rollback testing for
older stores remain open release gates.

Raw evidence: [`BSTATE_LONGRUN_10000_COMPACTION.json`](BSTATE_LONGRUN_10000_COMPACTION.json), [`BSTATE_LONGRUN_25000_COMPACTION.json`](BSTATE_LONGRUN_25000_COMPACTION.json).
