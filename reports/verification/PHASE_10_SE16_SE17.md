# Phase 10 — deterministic SE16/SE17 research hardening

Status: PASS for research-only scope.

Commit: `a4c8497`

Changes:

- SE16 keeps only the best bounded candidate set and sorts results by digest,
  offset and fingerprint. Exact-byte verification remains available and no
  candidate limit is relaxed.
- SE17 sorts dependency closure output canonically by digest after cycle,
  missing-base and depth validation.

Verification:

- `zig test src/research/similarity_index.zig`: 4/4 passed.
- `zig test src/research/dependency_graph.zig`: 4/4 passed.
- `python3 scripts/verify-all.py --profile correctness --output /tmp/kokob-verify-se16-se17.json`: 14/14 passed.

No Core imports, WAL behavior, retention policy, experimental format or pack
retirement behavior changed. Linux crash evidence remains pending.
