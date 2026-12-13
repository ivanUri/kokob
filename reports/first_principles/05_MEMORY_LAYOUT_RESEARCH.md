# Memory layout research

The current Core uses Zig `AutoHashMap` projections, `ArrayList` event storage and owned byte slices. This keeps implementation straightforward and preserves immutable event payloads, but introduces hash-table metadata, pointer/slice indirection, allocator traffic and map cloning during staging. BState manifests are sorted arrays of entries and validate ancestor conflicts with binary search, which is locality-friendly compared with a full pairwise scan.

## Findings

- SE13/SE14 research nodes reconstruct 100,000 keys with about 8.0 MiB peak node bytes versus 625.4 MiB of full-clone accounting.
- The research benchmark is not a Core allocation trace and does not prove cache-miss or allocator behavior.
- The best likely production direction is a bounded, immutable, page-oriented index or segment with offsets/compact IDs for cold fields and a mutable delta for hot writes.
- A structure-of-arrays layout is attractive for batch traversal; a cache-aware B+ tree is attractive for persistent lookup. Neither should replace the current maps without replay, retention, crash and workload evidence.

## Required next measurements

Capture `@sizeOf`/alignment, allocation counts and bytes, working set, page faults and lookup distributions for identical workloads. ETW or a native Windows allocator trace is required for cache and page-fault claims. No disassembly or cache-counter claim is made in this batch.
