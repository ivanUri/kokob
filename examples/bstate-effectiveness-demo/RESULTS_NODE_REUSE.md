# Before/after: verified revision reuse

The same Node-style workload was run before and after enabling the previous
snapshot as a verified base manifest. Both runs used 3,282 baseline files,
250 packages and the same four-round mutation policy.

## Checkpoint totals

| Snapshot | Before | After | Change |
|---|---:|---:|---:|
| baseline | 28.741 s | 28.902 s | baseline capture, no previous snapshot |
| round-1 | 27.622 s | 1.023 s | 96.3% faster |
| round-2 | 28.150 s | 0.939 s | 96.7% faster |
| round-3 | 28.850 s | 1.002 s | 96.5% faster |

The three incremental checkpoints fell from 84.622 s to 2.964 s in total,
about 96.5% lower on this host. This is a single controlled-shape rerun, so it
is evidence of the optimization's effect rather than a universal benchmark
promise.

## Work avoided

| Metric | Before | After |
|---|---:|---:|
| New revisions, round-1 | 3,294 | 49 |
| Reused revisions, round-1 | 0 | 3,245 |
| New revisions, round-2 | 3,301 | 49 |
| Reused revisions, round-2 | 0 | 3,252 |
| New revisions, round-3 | 3,308 | 49 |
| Reused revisions, round-3 | 0 | 3,259 |
| Final physical store | 17,321,100 bytes | 13,204,068 bytes |

The optimized path still hashes the full source tree to prove content
identity. It avoids staging, capturing and verifying unchanged files. The
staged-copy hash is now computed during the copy itself, removing the second
full read of each changed file.

Base-manifest load and validation cost was about 9–10 ms per incremental
checkpoint in this run. Final restore matched every source SHA-256 digest.

Raw output: `run-node-reuse/results.json` (ignored by Git).
