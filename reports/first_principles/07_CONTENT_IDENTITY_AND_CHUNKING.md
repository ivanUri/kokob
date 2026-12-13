# Content identity, hashing and chunking

KokoB currently uses SHA-256 as authoritative content identity and preserves that compatibility across loose, packed and versioned paths. This is correct and portable. A non-cryptographic fingerprint may be used only to reject candidates or accelerate a lookup; it cannot silently replace authoritative verification or define collision behavior.

The writer currently hashes input while feeding the chunker, then stores immutable chunk records and a manifest. This is already a fused logical stream, but the complete cost includes chunk-boundary checks, digest lookup, compression decisions, writes and later verification. Fixed-size chunking is simple; gear/content-defined chunking can preserve sharing across insertions but adds CPU and boundary metadata.

## Decision table

| Technique | Likely benefit | Risk | Decision |
|---|---|---|---|
| SHA-256 compatibility | correct identity and migration stability | CPU cost | ADOPT |
| BLAKE3 authoritative replacement | faster/SIMD/parallel potential | format migration and compatibility | DEFER |
| XXH3 candidate filter | cheap negative lookup | collision misuse | RESEARCH |
| FastCDC/gear | better shifted-content sharing | boundary CPU and metadata | RESEARCH |
| byte delta | small edits | reconstruction amplification/worst-case | RESEARCH per policy |
| adaptive chunk size | workload-specific benefit | complexity and unstable semantics | RESEARCH |

No hash cycles/byte or chunker cycles/byte measurement is available yet. The next experiment must use identical bytes, collision-safe validation and a versioned identity design before any format change.
