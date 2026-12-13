# Information model

Let a logical state be `S = (O, R, M, Q)`, where `O` maps stable object identities to heads, `R` contains immutable revisions and content references, `M` is opaque bounded metadata, and `Q` is the set of retained roots and recovery facts. A transition `S -> S'` is represented by the changed object paths, new metadata, new content identities and the references needed to reconstruct the new root.

For a source distribution `X` and new state `Y`, the irreducible information is not universally `H(Y|X)` for one arbitrary file. It is the conditional description length under an explicit model and decoder. For a known base state, a changed-object manifest is close to `K * (identity + reference + metadata)` plus the bytes of content not already available. For independent random or encrypted data, conditional information approaches the full payload; deduplication and deltas then add overhead without reducing content bytes.

KokoB's immutable blobs, revisions and snapshots already implement structural sharing at content and reference level. Full snapshot manifests still contain one reference per selected item, while the current version projection keeps maps and a bounded canonical journal. A persistent root or segment can make snapshot publication independent of payload copying, but it cannot make durable publication zero-I/O.

## Representation decisions

| Workload | Preferred representation | Reason |
|---|---|---|
| small opaque payload | single content-addressed blob | avoids chunk/index overhead |
| large repeated payload | fixed/content-defined chunks plus manifest | shares unchanged chunks |
| random/encrypted payload | chunks or full blob, no delta expectation | low conditional redundancy |
| small insertion in large text | content-defined chunks or bounded delta candidate | resists shift amplification |
| immutable metadata roots | persistent index/immutable segments | shares historical structure |
| durable transition | WAL authority plus derived checkpoint | replay correctness remains explicit |

Entropy is an estimator input, never an exact universal denominator. All amplification reports must therefore state their reference representation and report absolute overhead when newly introduced content is zero.
