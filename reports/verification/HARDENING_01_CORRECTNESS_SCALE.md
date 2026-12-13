# KokoB & BState hardening evidence — correctness and scale

Date: 2026-12-13 (Asia/Bangkok)  
Platform: Windows 10, AMD64, Zig 0.17.1  
Branch: `hardening/correctness-recovery`

## Implemented in this batch

- BState manifests are stored as authenticated KokoB revisions. Snapshot
  metadata contains a small versioned pointer and snapshot membership retains
  the manifest revision.
- Manifest loading is paginated at the public SDK page limit (1,024), checks
  the manifest digest, and compares sorted membership in O(N log N).
- The old 500-entry ceiling is now 65,535 entries, with one reserved snapshot
  member and a 64 MiB manifest-byte limit.
- Base revision lookup uses binary search instead of a nested scan.
- MCP no longer accepts an executable override, rejects unknown arguments,
  bounds result sizes, and enforces initialize/notification lifecycle rules.
- Session lifecycle is durably journaled through atomic, synced JSON phase
  records. Native Windows absolute paths are accepted and overlap checks are
  separator/case aware.

## Evidence

| Check | Result |
|---|---|
| Core `zig build test` | PASS (rerun after changes) |
| BState `zig build` | PASS |
| BState `zig build test` | PASS, including session journal test |
| BState MCP handshake/tools/allowlist smoke | PASS |
| Session before/command/after end-to-end | PASS; journal phase `completed` |
| 1,000-file benchmark | PASS; 22.225 s initial, 0.138 s update, 999/1,000 reused, restore 3.095 s |
| 10,000-file benchmark | PASS; 228.843 s initial, 0.790 s update, 9,999/10,000 reused, restore 46.729 s |
| 10,000-file loader inspection | PASS; 10,000 manifest entries, keys `0` through `9999` |
| 1,000-file snapshot count | 1,001 members (1,000 files + manifest revision) |
| 10,000-file snapshot storage | 19,882,030 bytes / 20,011 files across two snapshots |
| Windows directory-sync status | `degraded` as designed; no full namespace power-loss claim |

The generated 1,000- and 10,000-file stores are under `.zig-cache/` and are
disposable benchmark artifacts. The source realistic fixture remains under
`test-fixtures/realistic-workload/` with its recorded aggregate SHA-256.

## Open gates

Zstd-enabled build/tests remain blocked on this Windows host because the
dynamic `zstd` library is not installed. The Linux crash/power-loss matrix,
hostile filesystem race tests, and full live workspace rollback transaction
remain open. This report does not certify production readiness or claim
Windows directory durability.
