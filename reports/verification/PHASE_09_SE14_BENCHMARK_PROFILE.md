# Phase 09 — SE14 benchmark profile after verification hardening

Status: PASS for local verification; production metadata integration remains gated.

Commit: `503ae6a7dbb4fe13fbe03b74586552834d2ddbf1`

Command:

```sh
python3 scripts/verify-all.py --profile benchmark --metadata-counts 1000 --metadata-batch-size 128 --metadata-timeout 120 --output /tmp/kokob-verify-benchmark-se14.json
```

Result: 25/25 cases passed, zero failed, zero blocked. The profile directly
executed all research module tests and passed Core, Zstd, C ABI, BState, A7,
native/system/metadata/SE benchmarks.

The research benchmark produced `all_reconstructed: true`. The benchmark
profile uses the default debug build for this executable, so its 1,000-object
research run is a smoke result only. ReleaseFast measurements are recorded in
Phase 08; neither result is a Store throughput or Linux durability claim.
