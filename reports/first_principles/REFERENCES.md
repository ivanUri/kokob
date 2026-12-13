# References

- Microsoft, [Flushing System-Buffered I/O Data to Disk](https://learn.microsoft.com/en-us/windows/win32/fileio/flushing-system-buffered-i-o-data-to-disk) — Windows buffering and `FlushFileBuffers` boundary.
- Microsoft, [I/O Completion Ports](https://learn.microsoft.com/en-us/windows/win32/FileIO/i-o-completion-ports) — asynchronous I/O and concurrency guidance.
- Microsoft, [Overlapped Operations](https://learn.microsoft.com/en-us/windows/win32/devio/overlapped-operations) — `FILE_FLAG_OVERLAPPED` contract.
- Microsoft, [Change Journals](https://learn.microsoft.com/en-us/windows/win32/fileio/change-journals) — NTFS USN journal and reconciliation constraints.
- BLAKE3 team, [official implementation and specification](https://github.com/BLAKE3-team/BLAKE3) — candidate cryptographic hash design; not adopted here.
- Shannon, [A Mathematical Theory of Communication](https://people.math.harvard.edu/~ctm/home/text/others/shannon/entropy/entropy.pdf) — entropy and conditional-information framing.
- Amdahl, [Validity of the single processor approach to achieving large scale computing capabilities](https://www.cs.unc.edu/~montek/teaching/comp790-spring05/amdahl.pdf) — serial fraction and scaling limits.
- Williams, Waterman and Patterson, [Roofline: An Insightful Visual Performance Model](https://www2.eecs.berkeley.edu/Pubs/TechRpts/2008/EECS-2008-134.pdf) — compute/memory-bound reasoning.
- Microsoft, [File I/O functions](https://learn.microsoft.com/en-us/windows/win32/fileio/file-management-functions) — native file-system API family.

The repository's existing reports also contain the experiment-specific source commits, host details and raw JSON links. External sources describe contracts and theory; they do not substitute for KokoB-specific measurements.
