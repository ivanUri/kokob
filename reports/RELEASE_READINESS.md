# KokoB release readiness

Status: **PARTIAL / NOT READY FOR PRODUCTION DURABILITY CERTIFICATION**

Tested implementation: `20bc28036af6602a6fbc9a522637ba28dac3159e` on Windows 10 Pro 19045, NTFS.

## Passed gates

- Architecture guard, Debug/ReleaseSafe/ReleaseFast builds and unit tests.
- Native BState build/tests, SDK examples, C ABI link/runtime and research tests.
- Exact BState reconstruction through 10,000 retained checkpoints after WAL-handle reuse.
- Native Windows filesystem, Unicode/spaces, hardlink, hidden/empty file, lock, process-reopen and MCP stdio tests.
- No confirmed critical data-loss or security defect was found in the executed matrix.

## Open gates and blockers

- Zstd verification is blocked because the system library is unavailable.
- Windows directory synchronization is unsupported, so integrity verification can be `degraded` even with zero missing/corrupt/unexpected entries.
- Process termination is not OS-crash or physical power-loss evidence; the Windows fault matrix remains incomplete.
- Current Core version journal limits long BState history; the 25,000 checkpoint run ended with `VersionJournalLimit`.
- The legacy Python system benchmark is obsolete after native migration and needs a native replacement.
- Codex CLI profile listing and native MCP E2E passed, but a real cloud Codex execution was blocked by missing login; Desktop integration was unavailable.

## Release decision

Do not push this branch to `main` as production-ready. The safe code/report commits may be preserved on the hardening branch. Before release, provide Zstd, implement or explicitly productize Windows directory-sync semantics, add native fault injection around WAL/pack/checkpoint publication, and design segmented version journals if histories beyond the current envelope are required.
