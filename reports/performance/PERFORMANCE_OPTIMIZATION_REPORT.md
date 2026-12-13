# Windows performance optimization report

## Executive result

The only retained code optimization in this batch is enabling WAL handle reuse in the native BState writer. It reduced the controlled 1,000-checkpoint workload from 47.992 s to 20.371 s, a 57.5% wall-time improvement, while all exact rollback checks remained PASS. The change does not disable WAL commits, flushes, verification, or directory durability policy.

## Confirmed bottleneck

Long-run phase instrumentation shows the dominant cost is Core capture/publication, which includes immutable revision publication, reference validation, version event commit and flush. Manifest loading is small at 1,000 checkpoints and grows gradually with the authoritative version journal. Workspace writes are sub-millisecond. This rules out full manifest clone/deserialization as the primary cause of the Windows long-run cost.

| Phase | Optimized 1,000 p50 | Optimized 10,000 p50 | Interpretation |
|---|---:|---:|---|
| Workspace write | 0.76 ms | 0.78 ms | Not the bottleneck |
| Manifest load | 0.37 ms | 2.99 ms | Grows with version journal replay |
| Capture/publication | 17.74 ms | 20.33 ms | Dominant cost |
| Total checkpoint | 18.98 ms | 24.04 ms | Above aspirational 10 ms target |

The P4 native benchmark also passed integrity checks; its 128-object loose ingest median was 2.987 s for batch-1/checkpoint-every-1 and 1.431 s for batch-16/checkpoint-every-16. These are different workloads and are not mixed with BState timings.

## Not claimed

The aspirational 200 MiB/s ingest, 500 MiB/s export and 10 ms checkpoint objectives were not achieved or certified. The 1 GiB/10 GiB/50 GiB/100 GiB cases were not run under the safe disk-space/time policy. RSS was not measured by the Linux-only probe on Windows. No cold-cache or cross-platform speedup claim is made.
