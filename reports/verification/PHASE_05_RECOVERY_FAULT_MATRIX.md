# KokoB & BState — recovery/fault matrix

Status: **PARTIAL**

This batch exercises the existing deterministic fault model and rollback state
machine. It does not claim that an in-process simulated fault is equivalent to
power loss.

## Results

- Core `zig build test -- --test-filter fault`: PASS.
- Core `zig build test -- --test-filter 'recovery|rollback|journal'`: PASS.
- BState native build and native tests: PASS.
- BState Python discovery with `KOKOB_BIN`: PASS, 11/11.
- BState session success/failure/SIGTERM classification: PASS.

The tested design preserves the committed prefix across deterministic storage
faults and rejects invalid rollback phase transitions/conflicting recovery
evidence. Journal records are published and synced before the next filesystem
mutation in the native rollback prototype.

Linux crash hooks, real process-kill recovery for native rollback and sudden
power-loss durability remain **BLOCKED/NOT_RUN** on this macOS host. Those gates
remain assigned to the manual Ubuntu workflow.
