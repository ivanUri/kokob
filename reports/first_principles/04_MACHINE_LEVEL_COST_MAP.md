# Machine-level cost map

## Ingest path

`application -> public SDK -> Engine/content Store -> chunker -> SHA-256 -> chunk batch -> loose/pack file -> manifest -> transaction/WAL -> sync -> state publication`.

The content writer streams input into a bounded chunk buffer, hashes input, cuts chunks, writes each new chunk through the chunk store and publishes a content manifest. A revision then references the resulting digest. The necessary scan is the input bytes; repeated work is any second scan for validation, repeated open/close, or full manifest/state cloning. The Core runtime counters expose logical and physical publication bytes, but OS/device I/O and instruction counters are not yet correlated.

## Read/restore path

`revision/snapshot lookup -> manifest/chunk lookup -> file reads -> digest verification -> destination atomic write -> sync/publication`.

Full-object reads authenticate all bytes. Range reads intentionally authenticate the whole loose object, while packed range mode has an explicitly weaker touched-chunk option. Physical restore is necessarily proportional to bytes written.

## BState checkpoint path

`filesystem enumeration/staging -> sorted manifest -> unchanged identity reuse -> Core capture/revision publication -> manifest object -> snapshot pointer -> WAL commit/flush -> retained history`.

The measured long-run phase breakdown identifies Core publication/WAL/flush as the dominant cost. Manifest loading grows at 10,000 checkpoints but remains smaller than capture/publication. Reusing one WAL handle removed repeated file-open/setup cost and improved 1,000 checkpoints by 57.5%.

## Recovery and reclamation

WAL scan validates segment ordering/hash chains and removes only supported incomplete final transactions in writable mode. WAL remains authoritative; catalog/checkpoint images are derived accelerators. Maintenance enumerates roots, marks reachability, creates a deterministic plan, then requires exclusive apply and verification. No physical-device write count is claimed.
