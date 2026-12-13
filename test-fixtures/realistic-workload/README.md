# KokoB realistic workload fixture

This fixture is the source data for the larger artifact/crawl-style functional test.
It is intentionally preserved between code revisions so the same bytes can be used
for regression testing.

## Contents

| Release | Objects | Bytes |
|---|---:|---:|
| `release1` | 512 | 21,635,072 |
| `release2` | 538 | 22,552,576 |
| `release3` | 564 | 23,789,568 |

Total: 1,614 files and 67,977,216 bytes.

The aggregate SHA-256 of sorted relative paths plus per-file SHA-256 values is:

```text
d3c65b77717fffc0d2c1327007f78d74f61c80115251f4244fc10766daaa3659
```

## Rerun

From the repository root, after building the current code:

```powershell
zig build
powershell -ExecutionPolicy Bypass -File .\scripts\test-realistic-fixture.ps1
```

The script creates a temporary KokoB store, writes all three releases, creates
snapshots, verifies integrity, restores each snapshot, and compares every output
file against the fixture's SHA-256.
