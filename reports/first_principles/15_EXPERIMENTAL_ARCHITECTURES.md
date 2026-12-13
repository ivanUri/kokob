# Experimental architectures

## Candidate A — compatibility optimization

Keep SHA-256, WAL authority, loose/pack formats and single-writer semantics. Reduce repeated opens, scans and validation; add bounded checkpoints only as derived accelerators. This is the only candidate currently integrated, and WAL-handle reuse has measured benefit.

## Candidate B — cache-oriented persistent metadata

Use immutable page/segment roots with compact offsets and a small mutable delta. Batch changed paths, share unchanged pages and checkpoint a root descriptor. Expected benefit is O(changed paths) update work and better locality; risks are page publication, torn writes, reclamation and migration.

## Candidate C — information-change-oriented adapter

Let an application record trusted transitions at write time. Use USN or full scan only to reconcile missing/untrusted changes. Persist content identity and changed object references, not a rediscovered full state. This can eliminate observation work but cannot remove content hashing when identity is not trusted.

All B/C mechanisms remain research-only. No architecture diagram is treated as evidence without an executable prototype and replay/fault gate.
