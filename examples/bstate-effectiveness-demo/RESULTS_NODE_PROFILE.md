# Detailed Node-style checkpoint profile

Run date: 2026-12-13 on Windows, native `ReleaseFast` BState CLI.

Workload: 3,282 files at baseline, 250 synthetic packages and 26 MB logical
data. `node_modules` remained in the workspace and was processed normally; it
was not excluded or stored separately. The profile was collected inside the
native checkpoint path with `bstate checkpoint ... --profile`.

## Checkpoint phase breakdown

| Snapshot | Total | Capture revision | Staged hash | Stage files | Source hash | Publish |
|---|---:|---:|---:|---:|---:|---:|
| baseline | 28.741 s | 19.033 s (67.0%) | 6.776 s (23.8%) | 2.216 s (7.8%) | 0.190 s | 0.025 s |
| round-1 | 27.622 s | 17.402 s (63.6%) | 7.185 s (26.3%) | 2.374 s (8.7%) | 0.193 s | 0.023 s |
| round-2 | 28.150 s | 17.933 s (64.4%) | 7.249 s (26.0%) | 2.280 s (8.2%) | 0.194 s | 0.024 s |
| round-3 | 28.850 s | 18.590 s (65.2%) | 7.279 s (25.5%) | 2.268 s (7.9%) | 0.195 s | 0.032 s |

This profiled rerun was warmer than the earlier unprofiled run recorded in
`RESULTS_NODE_PROJECT.md` (27.6–28.9 s versus 36.2–53.3 s). Those totals are
not treated as a speedup claim because cache and process state were not
controlled; the phase percentages above are the useful diagnostic result.

Average phase time per checkpoint:

- `capture revision`: 18.239 s;
- hash staged files: 7.122 s;
- stage source files: 2.285 s;
- source hash: 0.193 s;
- inventory before/after: 0.032 s combined;
- verify and publish: about 0.031 s combined.

The profile shows the hot path is the Core revision capture/storage work,
followed by hashing the staged copy. Directory enumeration and final publish
are negligible for this workload. Each checkpoint created a new revision for
all 3,282–3,308 files (`reused_revisions=0`) because this demo exercises the
ordinary filesystem checkpoint path, not the optional base-manifest reuse
path. Content-addressed storage still deduplicates physical payloads, but the
current path pays the per-file capture work again.

Restore remained correct: the final restored tree matched every source
SHA-256 digest. The raw profiled result is at
`run-node-profile/results.json` and is ignored by Git.
