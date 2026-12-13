# OS and I/O research

The backend uses portable Zig I/O and explicit sync/atomic publication. On Windows, the relevant native contracts are `CreateFileW`, `ReadFile`, `WriteFile`, `FlushFileBuffers`, locks and atomic replacement. Microsoft documents overlapped I/O and I/O completion ports as useful when many independent operations can be in flight; it also notes that simple/low-volume streams may be better served synchronously. KokoB's single-writer durability path is therefore not automatically improved by introducing IOCP.

USN change journals can reduce BState observation work, but journal identifiers, overflow, missing events, file identity reuse and races require reconciliation. Timestamps or notifications alone are not content identity. A safe adapter can use USN as a candidate set and fall back to a full scan whenever continuity or trust is lost. These semantics stay outside Core.

Memory mapping is not automatically faster: page faults, address-space pressure, lifetime/truncation and crash consistency must be measured against ordinary reads. No direct/unbuffered I/O or kernel driver was introduced.

## Evidence gaps

Windows directory synchronization is currently reported unsupported by the backend, so verification can be degraded. The harness measured file-level buffered and WriteThrough paths but did not capture ETW request counts, queue depth, physical sectors or NAND traffic.
