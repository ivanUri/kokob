# BState long-run scalability

Tested implementation commit: `bac1498de0e3330a85152dbab739c6c6273e909d`
Windows 10 Pro 19045, NTFS, ReleaseFast, 8 files x 256 bytes, deterministic mutations, retained checkpoints and fresh restore byte checks.

| Checkpoints | Before optimization | After `reuse_wal_handle` | Result |
|---:|---:|---:|---|
| 100 | 5.145 s | not rerun | PASS, 4 rollback checks |
| 1,000 | 47.992 s | 20.371 s (-57.5%) | PASS, 10 rollback checks |
| 5,000 | not measured before | 109.418 s | PASS, 10 rollback checks |
| 10,000 | not measured before | 245.972 s | PASS, 10 rollback checks |
| 25,000 | not completed | 706.753 s with projection compaction | PASS, 10 rollback checks |
| 50,000 | not run | not run | NOT_RUN; longer-duration workload |
| 100,000 | not run | not run | NOT_RUN; longer-duration workload |

The optimization sets `reuse_wal_handle=true` for the native BState writer. It preserves WAL commit and flush policy; it only reuses the already-open WAL handle. At 1,000 checkpoints p50 total checkpoint latency fell from 47.7 ms to 19.0 ms. The optimized 5,000-checkpoint p50/p95/p99 were 21.7/25.4/30.9 ms; at 10,000 they were 24.0/30.2/33.6 ms.

Phase timing shows the confirmed bottleneck is Core publication/WAL/flush work, not manifest load: at 1,000 optimized checkpoints p50 write was 0.76 ms, manifest load 0.37 ms and capture/publication 17.74 ms. At 10,000, manifest load p50 reached 2.99 ms while capture/publication remained 20.33 ms. The runner records one timing sample per checkpoint and emits 100 interval samples.

The new Core projection format compacts the materialized version state into an ordinary WAL import record before the event suffix reaches the old journal envelope. The WAL remains authoritative, the global revision ordinal is retained, and the 25,000 run reopened in a new process with all 25,000 snapshots visible. The 50k/100k workloads remain unmeasured; this is not a release certification for arbitrary history lengths.

Raw JSON: [`BSTATE_LONGRUN_RESULTS.json`](BSTATE_LONGRUN_RESULTS.json), [`BSTATE_LONGRUN_10000_COMPACTION.json`](BSTATE_LONGRUN_10000_COMPACTION.json), and [`BSTATE_LONGRUN_25000_COMPACTION.json`](BSTATE_LONGRUN_25000_COMPACTION.json).
