# Large Node-style project result

Run date: 2026-12-13 on Windows, native `ReleaseFast` BState CLI.

The synthetic project contained 250 packages under `node_modules`. Each package
had a package manifest, entry point, README, distribution file and eight library
modules. The application also contained 180 source files, 60 test files, 40
assets, `package.json` and `package-lock.json`.

`node_modules` was held unchanged between snapshots. Each later round changed
about 20% of `src`, updated `package-lock.json`, added 12 build files and
removed up to 5 files from the previous build output.

| Snapshot | Files | Logical bytes | Checkpoint | Physical store bytes |
|---|---:|---:|---:|---:|
| baseline | 3,282 | 25,905,773 | 36.249 s | 9,209,797 |
| round-1 | 3,294 | 26,446,449 | 42.427 s | 12,014,338 |
| round-2 | 3,301 | 26,675,825 | 48.347 s | 14,474,815 |
| round-3 | 3,308 | 26,905,201 | 53.297 s | 17,321,100 |

The final restore matched every source file SHA-256 digest. The store grew by
8,111,303 bytes across the three mutation rounds while retaining all four
snapshots. Checkpoint time increased from 36.25 s to 53.30 s even though the
3,000-file `node_modules` tree was unchanged. This indicates that the current
filesystem adapter still pays a substantial scan/hash/staging cost for a large
unchanged dependency tree.

The physical/logical ratio in this run is not a universal compression claim:
the generated fixture uses deterministic synthetic contents that compress more
than arbitrary JavaScript, native addons or media assets. Use a real checked-out
project for final capacity planning.

Raw output: `run-node-project/results.json` (ignored by Git so it can be rerun).
