# Phase 2 — BState native workflow and parity evidence

Status: **PASS for the verified native workflow; broader BState queue remains open**

Commit: `e72e753d6bad9ba061154cfec4a989bff4d35991`

The native namespace opening path is now idempotent. The first open creates the
`bstate` namespace; later native helper/runtime opens reuse its deterministic
namespace ID after `NamespaceExists`. This fixes repeated native checkpoints and
does not add a Core-specific namespace policy.

## Runtime evidence

On a disposable workspace containing two binary/text files:

1. Native `bstate checkpoint ... --trusted-quiescent` created a checkpoint.
2. `list` and `inspect` returned the checkpoint and two manifest entries.
3. Native `restore` wrote to a fresh destination.
4. Independent Python SHA-256 comparison matched both restored files.

Native/Python benchmark: 32 files × 4096 bytes × 2 rounds. The second round
modified one file and reused 31/32 revisions. Both rounds and final restore
completed successfully; measured checkpoint times were approximately 0.444 s and
0.060 s, with restore approximately 0.110 s. This is a disposable macOS
benchmark, not a cross-platform or power-loss claim.

## Verification

- `cd bstate && zig build` — PASS
- `cd bstate && zig build test` — PASS
- `python3 -m unittest discover -v` with `KOKOB_BIN` — 8/8 PASS
- `python3 bstate/benchmark.py --bin ./zig-out/bin/kokob --native ./bstate/zig-out/bin/bstate-native --files 32 --bytes 4096 --rounds 2` — PASS
- Native checkpoint/list/inspect/fresh-restore/hash comparison — PASS
- `python3 scripts/check-architecture.py` — PASS, 0 violations

Still open: native session lifecycle parity, mount crash matrix, adversarial
path-race behavior, permission/empty-directory fidelity, and Linux durability.
