# Remaining research

## Highest value

- segmented version journal/checkpoint prototype with replay equivalence;
- native Windows fault injection around WAL, pack, checkpoint and directory publication;
- ETW/WPA trace for cycles/byte proxies, file I/O requests, flush count, working set and page faults;
- production-compatible metadata overlay benchmark from 1,000 to millions of entries;
- BState comparison of full scan, USN candidate scan and application-integrated updates;
- chunker/hash/compression matrix on random, encrypted, repeated, shifted and append-only inputs.

## Explicit unknowns

Power-loss safety, NAND write amplification, cold-cache limits, exact filesystem allocation units, hardware performance counters, million-object production memory behavior, comparative Git/SQLite/RocksDB performance, macOS/Linux parity for the new Windows observations, and any claim of optimality.

## Progress ledger

Completed: FP-00 architecture map, FP-01 model, FP-02 lower-bound framing, FP-03 Windows calibration, inherited BState/metadata evidence review, decision table. Pending: FP-04+ deep profiling, candidate prototypes B/C, full cross-platform benchmark and mandatory release gates. No push is safe while the existing release blockers remain.
