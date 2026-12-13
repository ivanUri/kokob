# Metadata architecture comparison

| Candidate | Update | Historical sharing | Recovery | Decision |
|---|---|---|---|---|
| current hash maps + WAL replay | simple, map-copy staging | event/content sharing only | authoritative full replay | ADOPT as compatibility baseline |
| persistent radix/tree | changed-path nodes | strong | root/checkpoint proof required | RESEARCH |
| copy-on-write B+ tree | O(log_B N) pages | strong, good locality | page checksum + WAL protocol | RESEARCH |
| HAMT/CHAMP | expected O(1), structural sharing | strong | serialization design required | RESEARCH |
| immutable sorted segments/LSM | batch-friendly | segment sharing | manifest/WAL recovery | RESEARCH |
| flat/Robin-Hood/Swiss hash table | fast hot lookup | weak without persistence layer | rebuild/checkpoint cost | REJECT as sole persistent format |

SE13 and SE14 are the strongest current candidates by measured memory behavior: both reconstructed correctly through 100,000 objects and used roughly 8.0 MiB peak node bytes. SE14 incremental metadata was slightly slower than SE13 in the recorded runs (0.245 s vs 0.234 s at 100,000), so the choice cannot be made from memory alone. Neither is integrated because WAL/replay equivalence, crash evidence, root release and compatibility are missing.

The target is a Pareto frontier: page locality and batch writes may favor segments/B+ trees; update sharing and historical roots may favor persistent trees/HAMT. A single winner has not been demonstrated.
