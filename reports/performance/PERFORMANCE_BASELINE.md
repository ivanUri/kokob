# KokoB performance baseline

Tested tree: `80ec5be1418a6dcc1562a95864d36d3a8226353c`

The historical `/tmp/kokob-system-report.json` supplied earlier was generated at `f075f592...`, with 64 files and 491,837 logical bytes. It is retained as historical evidence only; the current generator/configuration produced 546,443 logical bytes, so a direct speedup claim would be invalid.

The current reproducible native baseline is the 64-file, 8 KiB workload:

| Phase | Result |
|---|---:|
| Logical input | 524,288 bytes |
| Ingest | 0.0387 s |
| Reopen | 0.0062 s |
| Export | 0.0298 s |
| Consolidation estimate | 0.0103 s |
| Final store bytes | 547,504 |
| Verification | PASS |

The host load was high and the benchmark cache was uncontrolled. Peak RSS was not reported by the P1/P4 benchmark harness on macOS; only the system workload supplied a child RSS observation (~29.9 MiB). Results should be rerun on an idle Linux host with the full workload matrix before making PE1–PE10 performance claims.
