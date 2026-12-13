# Metadata scalability

The native research benchmark was run at 2,000, 10,000 and 100,000 objects with batch size 128 on Windows ReleaseFast. Both SE13 reclamation and SE14 incremental metadata reconstructed every key/value correctly.

| Objects | Full clone time | SE13 time | SE14 time | Full-clone accounting | SE13/14 peak node bytes |
|---:|---:|---:|---:|---:|---:|
| 2,000 | 0.326 ms | 5.007 ms | 4.969 ms | 245,760 | 174,680 |
| 10,000 | 7.228 ms | 23.173 ms | 25.127 ms | 6,309,888 | 814,680 |
| 100,000 | 648.846 ms | 234.418 ms | 244.776 ms | 625,399,808 | 8,014,640 |

The full-clone number is a benchmark accounting model, not a claim about production Core allocations. At 100,000 objects, SE13/SE14 use roughly 8.0 MB of peak node bytes versus 625.4 MB of clone-entry accounting. No million-object case was run because the full-clone comparison would exceed a safe allocation/time budget. Root release and reconstruction checks passed in the completed cases; no production integration was made.
