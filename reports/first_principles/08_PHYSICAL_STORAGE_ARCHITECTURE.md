# Physical storage architecture

The current design combines immutable loose objects/manifests, optional packed chunks, append-only WAL segments, checkpoint images and atomic publication. This separates logical identity from physical location and allows verification to classify orphans without treating them as roots.

The minimum exact durable representation is: authoritative transaction records sufficient to reconstruct the logical root, content bytes or references to already durable content, integrity identifiers, and enough ordering/publication metadata to recover after interruption. Derived catalogs and checkpoint images reduce startup work but cannot authorize data loss while WAL is authoritative.

## Candidate comparison

| Candidate | Strength | Main cost | Decision |
|---|---|---|---|
| current loose + packs + WAL | compatibility and auditability | filesystem metadata/open overhead | ADOPT baseline |
| immutable segments | sequential writes and batch publication | compaction/reclamation | RESEARCH |
| page/COW storage | locality and structural sharing | torn-page protocol, page index | RESEARCH |
| log-structured hybrid | write coalescing | read amplification and GC | RESEARCH |
| extent/slotted pages | less small-object overhead | allocator complexity | RESEARCH |

The Windows calibration shows a large difference between buffered writes and WriteThrough+Flush. This makes barrier count and small-file publication first-order design variables. Device-level NAND amplification remains unknown.
