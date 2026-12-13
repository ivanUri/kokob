# Recommended architecture

1. Keep the domain-neutral Core, SHA-256 compatibility and WAL authority.
2. Introduce a segmented version journal and derived root/checkpoint index behind a versioned format, with full replay fallback and migration tooling.
3. Evaluate a compact persistent metadata overlay (B+ tree, radix tree or HAMT) using identical event semantics; adopt only after crash/replay/retention tests.
4. Keep BState as an adapter. Add an application-integrated transition API, then use USN only as a candidate accelerator with continuity checks and full-scan reconciliation.
5. Fuse hash/chunk/dedup/compression decisions in bounded streaming buffers; preserve authoritative identity and expose candidate fingerprints only as an optimization.
6. Batch immutable segment writes where the durability contract permits; measure barriers and OS I/O before adding asynchronous I/O.
7. Parallelize preprocessing only after measuring single-writer bottlenecks and memory pressure.

This architecture minimizes unnecessary work while keeping exact reconstruction, format compatibility and recovery authority explicit. It is a staged recommendation, not authorization for an irreversible migration.
