# Concurrency research

The supported contract is one writer and independent read-only sessions; a single handle is not a concurrent reader/writer object. This is a deliberate correctness boundary. The current workload is dominated by publication and durability, so adding threads before reducing unnecessary work risks lock contention and cache loss.

Safe parallel candidates are independent preprocessing, hashing/chunk preparation, compression and read verification, provided output order, bounded memory and the single-writer commit protocol remain deterministic. Amdahl's law limits benefit when WAL sync/publication is serial. No lock-free or multi-writer design is integrated.

Next measurement: run identical ingest/read workloads at 1, 2, 4, 8 and 16 workers, record throughput, tail latency, working set and correctness, and distinguish CPU-bound preparation from serialized durability.
