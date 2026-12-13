# BState effectiveness demo

This is a small, repeatable application-level workload for evaluating BState
against a changing project directory. It creates 120 files, records four
snapshots, modifies/adds/deletes files between snapshots, calculates diffs,
restores the final snapshot into a fresh directory and compares every restored
SHA-256 digest.

The workload is intentionally larger than a hello-world example but small
enough to run on a developer machine in a few seconds. The report records:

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

The script builds the native BState CLI when it is not already available. All
generated data is contained in this demo directory under `run/`; rerunning the
script recreates only that demo data. The raw result is written to
`run/results.json`.

This is an effectiveness and correctness demonstration, not a durability
certification. It does not simulate process kill, power loss or hostile source
changes.
