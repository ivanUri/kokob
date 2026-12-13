# BState long-run scalability

Tested implementation commit: `20bc28036af6602a6fbc9a522637ba28dac3159e`  
Windows 10 Pro 19045, NTFS, ReleaseFast, 8 files x 256 bytes, deterministic mutations, retained checkpoints and fresh restore byte checks.

| Checkpoints | Before optimization | After `reuse_wal_handle` | Result |
|---:|---:|---:|---|
| 100 | 5.145 s | not rerun | PASS, 4 rollback checks |
| 1,000 | 47.992 s | 20.371 s (-57.5%) | PASS, 10 rollback checks |
| 5,000 | not measured before | 109.418 s | PASS, 10 rollback checks |
| 10,000 | not measured before | 245.972 s | PASS, 10 rollback checks |
| 25,000 | not completed | `VersionJournalLimit` | BLOCKED by current Core envelope |
| 50,000 | not run | not run | NOT_RUN; same envelope |
| 100,000 | not run | not run | NOT_RUN; same envelope and unsafe duration |

The optimization sets `reuse_wal_handle=true` for the native BState writer. It preserves WAL commit and flush policy; it only reuses the already-open WAL handle. At 1,000 checkpoints p50 total checkpoint latency fell from 47.7 ms to 19.0 ms. The optimized 5,000-checkpoint p50/p95/p99 were 21.7/25.4/30.9 ms; at 10,000 they were 24.0/30.2/33.6 ms.

Phase timing shows the confirmed bottleneck is Core publication/WAL/flush work, not manifest load: at 1,000 optimized checkpoints p50 write was 0.76 ms, manifest load 0.37 ms and capture/publication 17.74 ms. At 10,000, manifest load p50 reached 2.99 ms while capture/publication remained 20.33 ms. The runner records one timing sample per checkpoint and emits 100 interval samples.

The 25,000 run reached the existing Core version journal bound (32 MiB / 65,536 events) after about 11 minutes. BState publishes multiple version events per checkpoint, so 50k/100k history requires a deliberate segmented/version-journal design; increasing a benchmark guard would not solve it. No format limit was weakened.

Raw JSON: [`BSTATE_LONGRUN_RESULTS.json`](BSTATE_LONGRUN_RESULTS.json), `BSTATE_LONGRUN_5000_OPTIMIZED.json`, and `BSTATE_LONGRUN_10000_OPTIMIZED.json`.
