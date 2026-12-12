# KokoB — SE11/SE12 storage-efficiency evidence

Status: **PARTIAL**

The independent native benchmark and optional Zstd path completed with verified
reconstruction/integrity. No experimental encoding is enabled in Core.

## Native SE11/SE12 corpus

Workload: deterministic 256 KiB corpus, 31 versions including the initial
version, 100 edited bytes per later version.

| Representation/model | Bytes |
|---|---:|
| Raw logical copies | 8,126,464 |
| Fixed 64 KiB unique payload | 2,228,224 |
| Gear CDC unique payload | 4,097,165 |
| Authenticated prefix delta model | 5,400 |
| Authenticated wire delta model | 6,307 |

All native delta reconstructions passed. Prefix-delta encode time was
114.392 ms total; wire-delta encode time was 320.935 ms total. These are
research models, not a production pack format or physical Core-store size.

## Optional Zstd evidence

The existing Zstd benchmark passed with Zstd 1.5.6, healthy verification and
no missing/corrupt/unexpected objects. On its separate 1 MiB packed workload:
ingest median was 0.078 s, restore median 0.057 s, packed logical bytes
3,145,808, stored chunk bytes 1,104,245, compression ratio 1.949 and dedup
ratio 1.461.

This Zstd workload is not byte-for-byte matched to the native delta corpus, so
it is **auxiliary evidence**, not a winner declaration. Production formats
remain disabled by default.
