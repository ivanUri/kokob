# KokoB & BState — current HEAD baseline

Status: **PARTIAL**

This is the BATCH 0 rerun against current `main`, not the earlier `3f8662a`
baseline.

## Environment and resources

- Commit: `f899dd8ba2264934cacc672e9d3644de372a9d29`
- macOS 15.3 / Darwin 24.3.0 / arm64 / 8 logical CPUs
- Zig 0.17.1; Python 3.15.2
- RAM: 16 GiB installed; approximately 1.2 GiB free at benchmark start
- APFS: approximately 2.6 GiB free at benchmark start

## Verification matrix

| Area | Status | Evidence |
|---|---|---|
| Architecture guard | PASS | 0 violations |
| Core debug/release/unit | PASS | debug, ReleaseFast and unit test commands |
| Zstd | PASS | build and unit tests |
| Research SE13/SE14/SE16/SE17 | PASS | individual filtered tests |
| Stateless C ABI | PASS | build, C link and identity runtime |
| BState native | PASS | `zig build`, `zig build test` |
| BState Python without binary | PARTIAL | 8 tests, 7 pass, 1 documented skip |
| BState Python with `KOKOB_BIN` | PASS | 8/8 pass |
| Native SE smoke | PASS | `all_reconstructed=true` |
| Native/system/A7 benchmarks | PASS | all completed integrity checks healthy |
| macOS lock/process crash | PASS | lock and process-kill harnesses |
| Linux persistence crash matrix | BLOCKED | all Linux-only scripts exit 77 on macOS |

## Benchmark results

- Native unique: 524288 logical bytes, 64 validations, 527408 new pack bytes,
  547504 total store bytes.
- Native 90% duplicate: 524288 logical bytes, 7 validations, 57 validation
  reuses, 57728 new pack bytes, 71668 total store bytes.
- Native SE smoke: 65536 bytes/version × 9 versions, prefix delta 1664 bytes,
  wire delta 1884 bytes, all reconstructions true.
- System: 32 files, 299078 logical bytes, 32 restored files, healthy verify,
  301892 final store bytes, child peak RSS 30932992 bytes. Wall times were
  0.977 s checkpoint, 1.064 s restore and 0.078 s verify.
- A7 bundle/maintenance regression: PASS.

Raw reports are in `/tmp/kokob-native-unique-batch0.json`,
`/tmp/kokob-native-duplicate-batch0.json` and `/tmp/kokob-system-batch0.json`.

## Exact command groups

- Architecture guard, Core debug/ReleaseFast/unit, Zstd build/tests,
  C ABI build/link/runtime, perf/SE builds, research filters, BState builds,
  both Python test modes, native SE smoke, native unique/duplicate benchmark,
  system benchmark and A7 regression.
- Crash hooks build, cross-process lock, process-kill recovery and all six
  Linux-only crash scripts.

## Remaining blockers

Linux crash/persistence boundaries, sudden power-loss durability, Windows
exact-head verification, full BState session/mount/fidelity verification and
large-scale resource limits remain open. No production format, retention,
pack-retirement, WAL-truncation or full runtime C ABI claim is made.
