# BState effectiveness demo

This is a repeatable application-level workload for evaluating BState against a
changing project directory. The default profile creates 120 files. The
`node-project` profile creates a larger Node-style project with source, tests,
assets, manifests and a generated `node_modules` tree containing many packages
and library files.

Both profiles record four snapshots, modify/add/delete files between snapshots,
calculate diffs, restore the final snapshot into a fresh directory and compare
every restored SHA-256 digest. The report records:

- source file count and logical bytes per round;
- checkpoint wall time;
- BState physical store bytes and file count;
- snapshot list and diff output;
- final restore equality.

## Run

From the repository root:

```powershell
powershell -ExecutionPolicy Bypass -File .\examples\bstate-effectiveness-demo\run-demo.ps1
```

Run the larger Node-style workload:

```powershell
powershell -ExecutionPolicy Bypass -File .\examples\bstate-effectiveness-demo\run-demo.ps1 -Profile node-project -RunName run-node-project -NodePackages 250
```

The Node profile keeps `node_modules` unchanged between snapshots, which
models a normal application commit where dependencies are installed once but
source, lockfile and build output change. Increase `-NodePackages` for a
larger dependency tree.

Use `-MutationPercent` to exercise low-churn or high-churn workloads. A large
generic run with `-Files 5000 -MutationPercent 90` also exercises the internal
4,096-file batch chunking.

The checkpoint command also accepts the internal `--profile` flag. The demo
uses it automatically and stores native phase timings for inventory, hashing,
staging, revision capture and publication in the raw JSON report. See
`RESULTS_NODE_PROFILE.md` for the measured breakdown.

Incremental checkpoints now load the latest verified snapshot manifest and
reuse revisions whose content hash is unchanged. The comparison is recorded in
`RESULTS_NODE_REUSE.md`.

Changed files are also ingested through a bounded revision batch. The combined
result is recorded in `RESULTS_NODE_BATCH.md`.

The 5,000-file, 90%-mutation stress result is recorded in
`RESULTS_HIGH_CHURN.md`.

Repeatability data is recorded in `RESULTS_REPEAT.md`; it is explicitly not a
physical cold-cache benchmark.

The script builds the native BState CLI when it is not already available. All
generated data is contained in this demo directory under the selected run
directory; rerunning the script recreates only that demo data. The raw result
is written to `<run-directory>/results.json`.

This is an effectiveness and correctness demonstration, not a durability
certification. It does not simulate process kill, power loss or hostile source
changes.
