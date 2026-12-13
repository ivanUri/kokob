# KokoB/BState Zig migration

Status: active, incremental migration. Zig is the implementation language for
Core, BState runtime, integration entrypoints, benchmarks and BState tests.
The former Python runtime and BState tests have been removed after native
parity verification.

## Native entrypoints now available

Built from bstate/ with zig build:

- bstate: native BState CLI and public SDK adapter.
- bstate-mcp: stdio JSON-RPC MCP server with explicit checkpoint, diff,
  status and verify tools.
- bstate-session: before/after checkpoint session runner with direct argv
  execution and preserved command exit status.
- bstate-codex: Codex launcher implemented on the native session runner.
- bstate-benchmark: deterministic checkpoint/reuse/restore benchmark.
- bstate-longrun: long-running checkpoint and exact historical rollback
  benchmark; it retains every checkpoint and is not a production format gate.
- kokob-architecture: native architecture boundary guard.
- kokob-verify: native correctness runner with JSON output.

The native checkpoint path verifies source stability, reuses unchanged
revisions from a validated base manifest, and publishes the snapshot through
the existing KokoB SDK. The BState writer reuses its WAL handle for long runs.
Core also compacts materialized version state into a WAL-authoritative KOVP
projection while preserving the global revision ordinal; commit/flush policy,
preserve-all retention and experimental-format defaults are unchanged.

Windows verification at commit `bac1498` passed the native build/tests,
filesystem adapter, process-reopen, lock and MCP stdio checks. The long-run
benchmark records phase timings and exact rollback checks through 10,000
checkpoints. Projection compaction now allows the verified 25,000-checkpoint
history to complete and reopen in a new process; 50,000/100,000 histories
remain unmeasured. This is a format/recovery follow-up, not a reason to restore
the Python runtime.

## Remaining migration order

1. Port the Python BState tests to Zig tests and make the native suite the
   correctness gate.
2. Port scripts/verify-all.py and the benchmark drivers to a Zig verification
   executable; keep JSON report schema stable.
3. Port recovery/reference/fidelity test harnesses and Linux crash orchestration
   without enabling the manual workflow automatically.
4. Port the remaining repository-level benchmark and verification scripts,
   then remove those Python scripts in separate parity batches.

The MCP profile is local-only and now points at bstate-mcp; global Codex
configuration is unchanged.

The native correctness profile can be run with:

    zig build verify
    ./zig-out/bin/kokob-verify --output /tmp/kokob-verify.json

It currently covers architecture, Core debug/Zstd build and tests, BState
build/tests and the native BState benchmark smoke. Linux crash testing remains
manual and is intentionally reported as not-run.
