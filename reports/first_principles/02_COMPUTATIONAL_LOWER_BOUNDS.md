# Computational lower bounds

The following claims use a RAM model for in-memory work and an external-memory model for persistent state. `N` is object count, `V` retained versions, `K` changed objects, `D` supplied bytes, `U` unique bytes, `M` metadata bytes, `B` page/chunk size and `C` cache capacity.

| Operation | Necessary work | Achievable target | Current evidence |
|---|---|---|---|
| ingest | inspect supplied bytes and establish identity | Ω(D) unless trusted identity is supplied and accepted | SHA-256 streaming path |
| dedup | identify candidate content and resolve collisions | expected O(D/B) chunk/index probes | no hash-cycle counters yet |
| lookup | identify key and traverse index | O(log_B N) external or expected O(1) hash lookup | current maps/replay |
| metadata update | encode changed paths and publish root | O(K log_B N) persistent tree, plus durability | SE13/SE14 research only |
| snapshot | establish a root and durable reference | O(1) logical, nonzero persistent publication | current item list/WAL |
| logical rollback | select a prior root/revision | O(1) logical after indexed root lookup | restore appends immutable revision |
| physical restore | write requested output bytes | Ω(bytes restored) | BState restore checks |
| recovery | validate/replay uncheckpointed authoritative records | proportional to suffix or journal unless indexed | current full replay authority |
| reclamation | discover reachable set and delete/move dead records | Ω(reachable metadata + reclaimed records) | explicit maintenance path |

An O(1) snapshot or rollback is a logical complexity statement only. A durable commit still requires ordering, write and persistence-barrier work, and a physical restore still requires output data movement. Current Core `State.stage` shares event bytes but clones projection maps; this is an implementation cost rather than a mathematical requirement.
