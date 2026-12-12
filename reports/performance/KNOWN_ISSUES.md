# Known issues and verification limits

- The Linux persistence-boundary, P1, P2, P3, P4 and version-checkpoint crash matrices were not runnable on this macOS host. They now fail closed as explicit skip (`77`) instead of misleading process errors.
- The host had a high load average (roughly 22–25 on 8 logical CPUs) and low free disk during verification. Performance numbers are smoke measurements, not release baselines.
- P1/P4 benchmark RSS probes returned `null` on macOS. The end-to-end system runner measured child peak RSS of 31,326,208 bytes, but this is not a general memory limit proof.
- Process-kill testing, even when run on Linux, is not power-loss evidence.
- The Zstd benchmark used the system library 1.6.0; the dependency is not vendored or distribution-pinned.
- Pack utilization remains low for small-file workloads because the workload creates many small manifests/records. Larger representative workloads are required before selecting consolidation or layout changes.
- The historical report at `f075f592...` and the current system run use different tested code/configuration and must not be used for an unqualified speedup claim.
- Untracked `testdata/` and generated `bstate/__pycache__/` were intentionally not committed.
