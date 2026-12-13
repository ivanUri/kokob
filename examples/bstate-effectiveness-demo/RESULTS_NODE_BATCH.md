# Final Node-style optimization result

This run includes both optimizations:

1. reuse revisions from the latest verified base manifest;
2. ingest changed files through one bounded revision batch, with staged-file
   hashing performed during the copy.

Workload: 3,282 baseline files, 250 packages, four snapshots and the same
20%-source-change mutation policy used by the earlier reports.

| Snapshot | Before all optimizations | Final optimized |
|---|---:|---:|
| baseline | 28.741 s | 9.150 s |
| round-1 | 27.622 s | 0.519 s |
| round-2 | 28.150 s | 0.570 s |
| round-3 | 28.850 s | 0.479 s |

The three incremental checkpoints fell from 84.622 s to 1.568 s. The final
optimized run completed all four checkpoints in 10.718 s, including the full
initial capture.

The final profile created 3,282 revisions for the baseline and only 49 new
revisions per incremental round. The remaining files reused their verified
revision IDs. Final restore matched every source SHA-256 digest.

The final physical store was 12,464,684 bytes, compared with 17,321,100 bytes
in the original unoptimized run. Storage numbers remain workload and cache
dependent; correctness and phase timings are the primary evidence here.

The ordinary checkpoint path still hashes the source tree and performs a final
consistency scan. That cost is intentionally retained for correctness. Crash,
power-loss and old/new format migration evidence remain separate release gates.

Raw output: `run-node-batch/results.json` (ignored by Git).
