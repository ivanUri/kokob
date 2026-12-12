# KokoB system verification

Date: 2026-12-12 (Asia/Ho_Chi_Minh)

Tested tree: `80ec5be1418a6dcc1562a95864d36d3a8226353c`

Environment: macOS 15.3 / Darwin 24.3.0, arm64, 8 logical CPUs, 16 GiB RAM, APFS, Zig 0.17.1. The host was heavily loaded during the run (load average about 22–25) and had less than 8 GiB free disk, so timings are functional observations rather than a clean performance baseline.

## Verification results

| Area | Result |
|---|---|
| Architecture guard | PASS — 0 violations |
| Root `zig build` | PASS |
| Root `zig build test` | PASS on rerun |
| ReleaseFast build | PASS |
| Native `perf` build | PASS |
| Zstd build and tests | PASS; system libzstd 1.6.0 |
| C ABI build/link/runtime example | PASS |
| BState Zig build | PASS after adding Zig 0.17 fingerprint |
| BState Python tests | PASS — 2/2 |
| Cross-process lock | PASS |
| Portable process-crash recovery | PASS |
| A7 bundle/maintenance regression | PASS |
| Linux persistence crash matrices | SKIP — current host is macOS |

## End-to-end system workload

Command: `python3 scripts/benchmark-system.py --files 64 --min-bytes 1024 --max-bytes 16384 --rounds 3 --seed 20261212`.

- 64 files, 24 directories, 546,443 initial logical bytes.
- Checkpoints: 5.213 s, 0.588 s, 0.414 s.
- Final restore: 5.416 s; content match: true.
- Verify: `healthy`; missing/corrupt/unexpected/recovery-required: zero.
- Final store bytes: 593,276.
- Child peak RSS: 31,326,208 bytes (~29.9 MiB).
- Incremental rounds reused 63 revisions each.

This validates the tested application workflow and system telemetry. It does not establish power-loss durability or clean benchmark rankings.
