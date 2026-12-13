# Practical performance limits

The following are measured envelopes, not universal promises.

| Operation | Current measured | Dominant known resource | Gap/unknown |
|---|---:|---|---|
| memory copy envelope | 93,382 MiB/s (~91.2 GiB/s) warm | memory/cache | cache state and counters |
| sequential read envelope | 37,121 MiB/s (~36.2 GiB/s) warm | cache/OS path | physical device path |
| durable-style write envelope | 1,205 MiB/s (~1.18 GiB/s) | persistence barrier | device power-loss semantics |
| Core put 10 MiB | 177.8 ms loose | hashing/filesystem/publication | counters unavailable |
| Core chunked put 10 MiB | 657.4 ms ingest | chunking/metadata/I/O | adaptive policy not tested |
| BState checkpoint | 28.5 ms p50 at 25k with projection compaction | Core publication/WAL/flush | 50k/100k and crash-fault evidence |
| metadata research | 100k reconstructs | allocation/index model | production integration |

The gap to the machine envelope is not a single percentage: KokoB performs identity, integrity, metadata, atomicity and durability work that a raw copy does not. Efficiency must be compared to a semantically equivalent reference operation.
