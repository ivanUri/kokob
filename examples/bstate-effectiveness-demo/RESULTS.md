# Demo result

Run date: 2026-12-13 on Windows, native `ReleaseFast` BState CLI.

Workload: 120 initial files, 16 KiB each, four snapshots. Each later round
modified about 20% of existing files, added 10 files and deleted up to 5 files.

| Snapshot | Files | Logical bytes | Checkpoint | Physical store bytes |
|---|---:|---:|---:|---:|
| baseline | 120 | 1,966,080 | 1.629 s | 2,066,444 |
| round-1 | 125 | 2,048,000 | 1.539 s | 2,708,764 |
| round-2 | 130 | 2,129,920 | 1.641 s | 3,188,279 |
| round-3 | 135 | 2,211,840 | 1.638 s | 3,704,045 |

The final restore matched the source tree for every file SHA-256 digest. The
store grew by 1,637,601 bytes across the three mutation rounds while retaining
all four historical snapshots. Final physical storage was 1.675x the current
logical dataset because this demo intentionally retains historical revisions,
manifests and metadata.

This is a functional baseline, not a universal performance claim. The raw
machine-readable output is generated at `run/results.json` and is intentionally
ignored by Git so each run can use its own paths and timestamps.
