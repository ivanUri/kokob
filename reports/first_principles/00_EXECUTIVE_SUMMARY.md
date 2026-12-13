# KokoB first-principles research

Status: FP-00 through FP-03 baseline completed on the native Windows host. This is an evidence report, not a production-readiness certificate.

## Current conclusion

KokoB is fundamentally feasible as a domain-neutral, content-addressed, versioned state engine. Exact reconstruction is demonstrated for the completed Core and BState workloads, including 10,000 retained checkpoints and 100,000-object research metadata structures. The practical lower bound for a transition is the information that must be read, identified, made durable, and later reconstructed; no representation can remove genuinely new bytes or the durability barrier required by the contract.

The current implementation still performs avoidable work. BState historically rescanned and republished more state than the changed set, while Core version staging still copies maps and retains a bounded event journal. Reusing the WAL handle reduced the 1,000-checkpoint run from 47.992 s to 20.371 s, a measured 57.5% improvement, without weakening commit or flush policy. The remaining long-run bottleneck is Core publication/WAL/flush work, not manifest parsing.

## Evidence boundary

| Claim | Evidence | Status |
|---|---|---|
| Exact lossless reconstruction | Core tests, Windows verification, BState rollback checks | demonstrated |
| Content identity | SHA-256 verification and restore checks | demonstrated |
| Persistent metadata reduction | SE13/SE14 isolated research benchmark through 100,000 objects | research-only |
| Native Windows machine envelope | disposable PowerShell calibration, 5 rounds | measured, warm cache |
| CPU counters, cache misses, cycles/byte | no ETW/WPA/VTune/uProf capture | unavailable |
| Physical power-loss safety | no power-cut or hardware fault rig | unknown |
| Windows directory durability | unsupported by current backend, verification reports degraded | open risk |
| Zstd path | system library unavailable on this host | blocked |
| Long BState histories | 25,000 checkpoints with projection compaction and process reopen | demonstrated through 25k; 50k/100k unmeasured |

## Safe decision

The Core now includes a bounded WAL-authoritative materialized projection for long version histories. It is demonstrated through 25,000 checkpoints, but still needs migration, crash/fault-injection and longer-duration evidence before production certification. Application-integrated change capture may reduce observation cost, but USN or timestamps cannot replace content verification and must retain a full-scan reconciliation path.

## Commits

- Product code tested by the final Windows run: `bac1498de0e3330a85152dbab739c6c6273e909d`.
- Current research/evidence HEAD: `bac1498de0e3330a85152dbab739c6c6273e909d` before the evidence-only report commit on `hardening/correctness-recovery`.
- Earlier inherited Windows performance evidence was produced at `20bc28036af6602a6fbc9a522637ba28dac3159e`.
- Current `origin/main`: `5bfb9f15a64a49ff8a6f5a01f2a6447737117493`.
