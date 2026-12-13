# High-churn and large-batch result

Workload: 5,000 initial files, 4 KiB each, four snapshots, approximately 90%
of the files modified per incremental round. This exercises the revision batch
chunking path because one round has more than the 4,096-file batch limit.

| Snapshot | Files | New revisions | Reused revisions | Checkpoint |
|---|---:|---:|---:|---:|
| baseline | 5,000 | 5,000 | 0 | 15.909 s |
| round-1 | 5,005 | 4,492 | 513 | 14.370 s |
| round-2 | 5,010 | 4,514 | 496 | 14.558 s |
| round-3 | 5,015 | 4,519 | 496 | 14.613 s |

The final restore matched every source SHA-256 digest. This confirms that the
bounded batch implementation handles a batch larger than 4,096 by splitting
the changed revisions into multiple Core transactions while preserving the
final snapshot and restore result.

The raw output is at `run-high-churn/results.json` and is ignored by Git.
