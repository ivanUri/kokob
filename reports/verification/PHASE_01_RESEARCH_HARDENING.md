# Phase 1 — Research prototype hardening

Status: **PASS for isolated prototypes; production integration remains disabled**

Commit: `018df84bff34a0b162a508af7c77dfa079174aa0`

Implemented and verified:

- SE13 metadata reclamation now has a bounded reference-walk equivalence test.
- SE14 immutable metadata roots preserve older snapshots, cover tombstones and
  exercise a deterministic 128-update reference map. Version publication is
  advanced only after the new root is appended, so an append failure cannot
  publish a phantom version.
- SE16 adds `queryVerified`, a research-only exact-byte verification step after
  fingerprint prefiltering, with a false-positive rejection test.
- SE17 covers missing dependencies and the configured depth limit in addition to
  shared-base retention and cycle rejection.

Verification on macOS 15.3 arm64 / Zig 0.17.1:

```text
zig build test                                      PASS
zig build test -- --test-filter reclamation         PASS
zig build test -- --test-filter incremental         PASS
zig build test -- --test-filter similarity          PASS
zig build test -- --test-filter 'dependency closure' PASS
zig build -Doptimize=ReleaseFast                   PASS
python3 scripts/check-architecture.py               PASS (0 violations)
zig build -Dzstd=true && zig build test -Dzstd=true PASS
zig build se-bench + 64 KiB native smoke            PASS; all_reconstructed=true
cd bstate && zig build && zig build test             PASS
```

These tests establish prototype correctness and bounded failure behavior. They
do not authorize importing research code into the SDK/Engine, selecting an
experimental persistent format, changing recovery authority or enabling
destructive maintenance.
