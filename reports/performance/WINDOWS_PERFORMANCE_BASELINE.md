# Windows performance baseline

Tested implementation commit: `20bc28036af6602a6fbc9a522637ba28dac3159e`
Core P1 raw benchmark commit: `ff2339758bb04deb84e2e2ed2943076cbc9e4847`
Host: Windows 10 Pro 19045, Ryzen 9 5900X (24 logical processors), NTFS, Zig 0.17.1, ReleaseFast.

The 1 MiB and 10 MiB Core P1 workloads ran for three rounds per mode. Each restore was SHA-256 checked and `verify --json` found zero missing, corrupt, or unexpected entries.

| Logical size | Mode | Median ingest | Median restore |
|---:|---|---:|---:|
| 1 MiB | put | 40.5 ms | 19.4 ms |
| 1 MiB | put-fixed | 83.7 ms | 54.9 ms |
| 1 MiB | put-chunked | 83.9 ms | 53.7 ms |
| 10 MiB | put | 177.8 ms | 79.8 ms |
| 10 MiB | put-fixed | 568.8 ms | 326.7 ms |
| 10 MiB | put-chunked | 657.4 ms | 240.3 ms |

A 100 MiB attempt was stopped because the `put-fixed` small-object tail remained abnormally long on Windows. It is recorded as blocked, not as a throughput result. The 1 GiB and 10 GiB cases were not run under the safe disk-space policy. Peak RSS is unavailable because the existing probe is Linux-only; no Windows working-set value is presented as RSS.

The native BState benchmark completed 1,000 files x 4 KiB over three checkpoints in 22.336 s, 0.246 s, and 0.249 s; 999/1,000 revisions were reused on each update and fresh restore took 3.359 s. The observed benchmark tree was 13,430,706 bytes. These are warm/uncontrolled-cache observations, not release throughput guarantees.

Full machine JSON and raw benchmark outputs are in [`WINDOWS_PERFORMANCE_RESULTS.json`](WINDOWS_PERFORMANCE_RESULTS.json), `windows-p1-1-10.json`, and `windows-bstate-1000.json`.
