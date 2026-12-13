# Phase 08 — SE13 metadata reclamation prototype

Status: PASS for research-only scope; not production-ready.

Commit: `1f4404cbf695a2d9da9b19b3cbfb8095ce0e8756`

## Implemented

- Explicit root ownership and release.
- Reference-counted binary trie nodes with recursive reclamation.
- Duplicate-batch validation before any publication.
- Failure cleanup for every injected allocation-failure point.
- Randomized equivalence checks against a bounded reference map.
- ReleaseFast comparison executable: `zig build metadata-research-bench`.

The prototype is intentionally outside Core. It has no WAL, checkpoint, recovery, pack, retention or deletion authority.

## Verification

`zig test src/research/metadata_reclamation.zig`: 4/4 passed.

`python3 -m unittest -v scripts.test_verify_all`: 5/5 passed.

The verification runner was hardened in `98f7c241badaa1dc85e968bf98a7a91d4bb2bb30` to execute every research module with direct `zig test <file>` commands; this closed a false-positive risk from root-test filters that did not import those modules. At that commit, `python3 scripts/verify-all.py --profile correctness --output /tmp/kokob-verify-se14.json` passed 14/14 cases on macOS 15.3 arm64 with Zig 0.17.1. Linux crash verification was not part of this profile and remains pending.

## Benchmark

| Objects | Clone-model bytes | Prototype peak node bytes | Clone seconds | Prototype seconds | Reconstructed |
|---:|---:|---:|---:|---:|---|
| 1,000 | 57,344 | 94,720 | 0.000247 | 0.012430 | true |
| 10,000 | 6,309,888 | 814,680 | 0.010992 | 0.058037 | true |
| 100,000 | 625,399,808 | 8,014,640 | 0.553284 | 0.458004 | true |

These are research-model measurements. They are not Store throughput, OS write amplification or a production integration gate. The next gate is a Core-compatible overlay/publish design with WAL-equivalent validation, replay equivalence and Linux crash evidence.
