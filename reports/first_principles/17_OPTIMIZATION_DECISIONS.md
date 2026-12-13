# Optimization decision table

| Subsystem | Current limitation | Alternative | Measured benefit | Decision |
|---|---|---|---|---|
| BState WAL | repeated handle setup | reuse open WAL handle | 57.5% faster at 1,000 checkpoints | ADOPT |
| metadata projection | map copies and replay-shaped staging | persistent/page index | 8.0 MiB vs 625.4 MiB research accounting at 100k | RESEARCH |
| content identity | SHA-256 scan cost | BLAKE3/fast candidate filter | not measured with KokoB semantics | DEFER |
| chunking | boundary/index overhead | adaptive FastCDC/gear | not measured | RESEARCH |
| observation | full filesystem scan | USN candidate set + reconcile | not measured | RESEARCH |
| storage | loose small-object filesystem overhead | immutable segments/pages | not measured | RESEARCH |
| durability | barrier cost | group commit | no proof without contract change | DEFER |
| concurrency | serialized writer | parallel preprocessing | no scaling evidence | DEFER |
| Windows I/O | portable synchronous backend | overlapped/IOCP | no queue-depth experiment | DEFER |

Compatibility, correctness and durability remain higher priority than speculative throughput. Rejecting an unmeasured optimization is a valid result.
