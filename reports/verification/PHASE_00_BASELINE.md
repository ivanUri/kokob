# KokoB / BState — Phase 0 baseline

Status: **PARTIAL**

This baseline was rerun on the current `main` head, not inherited from an older
report. It establishes local macOS evidence and explicitly leaves Linux crash
durability unverified.

## Environment

- Commit: `3f8662abe7084fde9b7145749ff2e88c8ca40412`
- Platform: macOS 15.3, Darwin 24.3.0, arm64, 8 logical CPUs
- Zig: 0.17.1
- Python: 3.15.2
- Filesystem: APFS (host-reported)

## Result summary

| Area | Result | Evidence |
|---|---|---|
| Architecture boundary | PASS | `scripts/check-architecture.py`, 0 violations |
| KokoB Core debug/release/unit | PASS | `zig build`, ReleaseFast build, `zig build test` |
| Optional Zstd | PASS | Zstd build and unit tests; benchmark `put-zstd` healthy |
| Stateless C ABI | PASS | build, C compile/link and `examples/identity.c` runtime assertions |
| Zig examples | PASS | basic, artifact and state examples with valid file arguments |
| SE11/SE12 | PASS | native reconstruction and matched Zstd path; all reconstructed |
| SE13/SE14/SE16/SE17 | PASS | filtered research unit tests and full Core test suite |
| P1/P4/A7/system benchmarks | PASS | all completed cases verify healthy |
| BState | PASS locally | native build/tests; Python 8/8 with `KOKOB_BIN` |
| Linux crash matrix | BLOCKED | macOS correctly returns skip code 77; manual Ubuntu workflow is prepared |
| Release/cross-platform certification | PARTIAL | Linux/Windows and power-loss evidence are not established by this run |

## Commands

All commands below exited successfully unless marked otherwise.

- `python3 scripts/check-architecture.py`
- `zig build`
- `zig build -Doptimize=ReleaseFast`
- `zig build test`
- `zig build -Dzstd=true`
- `zig build test -Dzstd=true`
- `zig build -Dc-abi=true`
- `zig cc examples/identity.c -I zig-out/include zig-out/lib/libkokob_identity.a` and run the executable
- `zig build perf`
- `zig build se-bench`
- `zig build example` with a real input file, `zig build example-artifact`, `zig build example-state`
- `zig build -Dcrash-hooks=true`
- `bash scripts/test-cross-process-lock.sh`
- `bash scripts/test-process-crash.sh`
- `python3 scripts/test-a7-bundle.py --bin ./zig-out/bin/kokob`
- `cd bstate && zig build && zig build test`
- `cd bstate && python3 -m unittest discover -v`: 8 tests, 7 passed, 1 skipped because `KOKOB_BIN` was unset
- `cd bstate && KOKOB_BIN=../zig-out/bin/kokob python3 -m unittest discover -v`: 8/8 passed

The version-checkpoint, persistence-boundary, P1, P2, P3 and P4 crash scripts
returned their documented macOS skip code 77. They are not counted as passes.

## Benchmark evidence

- Native unique workload: 64 × 8192 bytes, 524288 logical bytes, 64 content
  validations, 527408 new pack bytes, status pass.
- Native 90% duplicate workload: 524288 logical bytes, 7 validations and 57
  validation reuses, 57728 new pack bytes, status pass.
- SE12: 131072 bytes/version × 17 versions; fixed unique payload 1179648 bytes,
  gear unique payload 1204486 bytes, prefix delta 3328 bytes, KOD1 wire delta
  3832 bytes, all reconstructions true. Optional Zstd case passed.
- P1: six raw/packed cases at 1 MiB and 2 MiB; all verification reports were
  healthy. Optional Zstd run added four 1 MiB cases, including `put-zstd`.
- P4: 12 loose/packed batch/checkpoint/WAL-handle configurations; all healthy.
- A7: hash, sorted and LSM prototype plus single/segmented layout and real
  replay workloads completed; this remains a research benchmark, not a Core
  layout decision.
- System workload: 32 files, 24 directories, 299078 logical bytes, content
  matching restore, healthy verification, final store 301892 bytes, child peak
  RSS 30621696 bytes.

Raw machine-readable reports are in `/tmp` for this run:
`kokob-p1-current.json`, `kokob-p1-zstd-current.json`,
`kokob-p4-current.json`, `kokob-a7-current.json`, `kokob-se12-current.json`,
`kokob-system-current.json`, `kokob-native-unique-current.json` and
`kokob-native-duplicate-current.json`.

## Capability and safety classification

- WAL/recovery, P1–P4 and BState are locally verified on this macOS/toolchain
  combination, but are not cross-platform or power-loss certified.
- SE11–SE17 are independently tested prototypes. They are not imported by the
  production SDK/Engine and do not select a persistent format.
- KOVC remains opt-in; WAL remains authoritative.
- Pack consolidation is planning-only. Retention remains preserve-all; no WAL
  truncation, revision pruning or pack retirement was enabled.
- The C ABI evidence covers stateless helpers only. Full runtime/store ABI is
  still deferred.

## Documentation drift recorded for follow-up

Several historical sections still say that the integrated tree was not built or
that BState/C ABI verification was not run. Those statements describe earlier
batches, but are easy to misread as current status. This report is the current
Phase 0 evidence; follow-up documentation updates add dated pointers without
rewriting historical claims.

## Not proven

- Linux process-kill/persistence-boundary matrices and Linux delta crash tests.
- Sudden power-loss durability.
- Windows build and namespace durability for this exact commit.
- Large-scale resource ceilings and clean-cache performance.
- Production promotion of any experimental delta, metadata, similarity or
  dependency format.
