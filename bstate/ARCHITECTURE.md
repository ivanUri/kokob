# BState architecture

Status: active Zig-first migration. The native BState runtime and integration
entrypoints are now the target implementation; Python remains a reference and
compatibility layer until parity gates close. Core is frozen for this work.
No changes outside bstate are required; missing public SDK capabilities are
documented as blockers, not implemented in Core.

## Boundaries

BState versions arbitrary application state. Filesystem workspaces are the first adapter; agent sessions are optional consumers. KokoB owns bytes, immutable revisions, explicit snapshot membership, durability and integrity. BState owns logical keys, checkpoint manifests, sessions, restore planning and adapter semantics. No private Core imports, new storage format, or direct WAL/pack access.

## Layers

- Interface: CLI first; native Zig application API next; optional MCP/GUI integrations later.
- Runtime: workspace identity, capture, checkpoint publication, history/diff, restore planner, recovery and session coordinator.
- Adapter: enumerate stable keys, bounded read, metadata, consistency capability; sink validates, stages, verifies and applies changes. Filesystem adapter first. Unknown semantics fail closed.
- Repository: public KokoB Zig SDK only for durable state. Native Zig now
  owns the runtime, MCP, session/Codex entrypoints and benchmark path. Python
  remains transitional until parity tests and matched measurements permit
  deletion.

## Data model

Workspace ID is stable and independent of display path. One dedicated store per workspace initially. Checkpoint ID is immutable; human labels are separate. A versioned canonical manifest contains workspace ID, adapter/schema version, parent checkpoint ID (optional), sorted unique logical keys, revision IDs, payload hashes, lengths and adapter metadata. Manifest revision and every referenced revision must be explicit members of one KokoB snapshot. Validate membership, key uniqueness, bounds and identity before exposing a checkpoint. Failed capture may leave orphan revisions; never expose an incomplete checkpoint. No pruning.

Session records associate before/after checkpoints with operation identity, timestamps and outcome; interrupted or failed sessions remain distinguishable. Session state is application metadata, not a Core feature. Named mutable heads and branches deferred until expected-head publication semantics can be guaranteed using existing SDK and application lock.

## Capture

Acquire application lock; validate workspace and store separation; enumerate bounded entries; stage stable bytes and hash; reuse unchanged revisions from verified parent; batch ingest changed payloads; publish manifest revision; publish explicit snapshot as final visibility boundary. Release lock. Detect changes during capture and fail or retry within bounds. No claim of atomic filesystem snapshot; quiescent source required initially. Never capture store, staging or journal directories. Explicit include/exclude policy; not a secret-detection guarantee.

## Restore and rollback

Fresh-directory restore is the default. Validate manifest and paths, stage payloads, verify hashes, publish only to a new destination. In-place rollback is opt-in: preview added/deleted/modified entries, compare current hashes with expected state, reject conflicts and unsupported file types, create verified backup checkpoint, persist recovery journal, stage replacement bytes, quarantine removals, apply per-file operations, verify final state, mark completed. Journal records intent and progress with durable writes; recovery reconciles actual hashes and journal, not blindly repeats operations. External writers are not controlled by application lock; require quiescence and revalidate before each mutation. No multi-file atomicity promise. On ambiguity stop and preserve backup/quarantine. No automatic deletion of backup.

## Suggested module layout (future)

```text
bstate/
  src/main.zig
  src/runtime/{workspace,capture,checkpoint,session,restore,recovery}.zig
  src/model/{manifest,identity,change}.zig
  src/adapters/filesystem.zig
  src/repository/kokob.zig
  tests/
  build.zig
  build.zig.zon
```

Keep existing Python files and native helper until replacement has verified parity. Do not introduce duplicate permanent business logic.

## Implementation queue

| ID | Priority | Deliverable / acceptance |
|---|---|---|
| BS9 | P0 | Audit existing Python/native behavior, manifest compatibility and public SDK contracts; inventory gaps without changing Core. |
| BS10 | P0 | Native application model and bounded canonical manifest validation; reject malformed, duplicate and mismatched membership; read existing manifests or explicit migration. |
| BS11 | P0 | Native workspace lock/identity and filesystem capture adapter; path confinement, exclusions, bounded reads, change detection. |
| BS12 | P0 | Single-process native capture and checkpoint publication using public SDK; verify parent reuse, interrupted publication and reopen. |
| BS13 | P0 | Native list/history/diff and fresh-directory restore; verify payload hashes and path safety. |
| BS14 | P0 | Durable rollback journal, conflict detection, verified backup, quarantine, recovery/resume; fault tests before enabling apply. |
| BS15 | P1 | Session lifecycle and command integration; record failure/interruption without silently restoring. |
| BS16 | P1 | Filesystem fidelity: explicit permissions, empty directories and symlink policy; platform tests. |
| BS17 | P1 | Named references, tags and optional branches with expected-head semantics; no arbitrary merge. |
| BS18 | P1 | CLI parity, migration and packaging; retire transitional Python path only after verification. |
| BS19 | P1 | Real workspace benchmarks, randomized reference-model tests and process interruption matrix. |
| BS20 | P2 | Optional MCP, application adapters and UI; no mandatory agent dependency. |

## Verification gates

Use disposable workspaces. Test empty trees, binary files, duplicate content, deletion, rename as delete/add, invalid paths, symlinks, concurrent edits, bounds, disk errors, interrupted capture and every rollback journal boundary. Compare restored bytes against independent reference manifests. Measure native versus Python latency, RSS and physical store bytes on matched corpora. Linux durability verification remains distinct from application tests. Existing user-supplied 9413e41 report verifies BState build and 2/2 tests only; it does not establish rollback safety or full architecture completion.

No implementation or tests performed for this architecture document. Keep Core unchanged.

## Capture-first implementation update

- P0 capture: Python bounded streaming, source identity checks and final inventory revalidation integrated. Consistency is quiescent-validated, never atomic. Native full capture remains pending.
- P0 manifest: duplicate JSON keys, object identity and exact membership validation added. Existing v1 manifests retained.
- P0 recovery: read-only recover command classifies interrupted rollback entries. Durable progress, resume and fault verification remain open.
- P0 before-image: managed.py cooperative replacement prototype checkpoints the workspace before replacing one existing file. Not wired into CLI; not an OS interceptor, not incremental, not safe against external concurrent writers. No directory durability guarantee.
- P1 session/reference work and P2 integrations/UI remain pending. Existing session wrapper unchanged.
- Capture unit tests authored; no execution/build/CI performed. No Core changes.

## Rollback durability follow-up

Added durable.py: atomic JSON replacement with file and parent directory fsync, durable directory creation, verified staged file replacement. Existing rollback now syncs intent before mutations, quarantine before unlink, parent directories after mutation, and verifies final expected file bytes before publishing completion. Recovery diagnostics compare backup manifest hashes and quarantine payload hashes. Added test_durable.py; not executed.

Limitations: POSIX-oriented directory fsync; unsupported platforms fail rather than claim durability. No automatic resume, stale-lock recovery, adversarial path-race protection, permission fidelity, or multi-file atomicity. Backup comparison is manifest-level, not a full payload verification. Full fault matrix and native capture remain P0. P1/P2 unchanged. No Core changes.

## Resume and session follow-up

- Explicit resume command selects an incomplete journal and bound workspace; verifies backup and baseline payloads through restore, checks current hashes against before/after, preserves verified quarantine and publishes completion after final verification. Conflicts stop execution. Partial/corrupt quarantine requires manual intervention.
- Added synthetic partial rollback and conflict test (not executed).
- Session wrapper now holds application lock across command execution and persists phase/exit status via durable JSON. Sessions command lists records. Hard process kill leaves last phase and potentially stale lock; manual lock inspection still required. No automatic rollback on command failure.
- POSIX-oriented, trusted quiescent workspace only; no adversarial path race or power-loss proof. Resume covers manifest paths only. Native capture, incremental before-image, filesystem fidelity, references, P2 adapters/UI and fault testing remain pending. No Core changes.

## Native ingestion and named references

Native helper now uses public putRevisionBatch rather than per-file transactions. Python still orchestrates capture and publication; native end-to-end capture remains open.

refs.py provides application-local named checkpoint heads, expected-head compare-and-set under application lock, bounded history and durable JSON publication. CLI: refs; ref-set NAME CHECKPOINT --create; ref-set NAME CHECKPOINT --expected OLD. This is a local reference registry, not branch checkout/merge or immutable tags. Sidecar must be preserved with store; no automatic pruning. Added test_refs.py, not executed. No Core changes.


## Architecture decision: transparent state versioning (supersedes capture priorities)

The primary filesystem product boundary is a managed mount, not a cooperative write API. Unmodified applications access the mounted workspace through ordinary filesystem operations. Existing checkpoint, session and managed-write interfaces remain useful secondary interfaces. Core remains frozen; use public SDK only.

Layers: platform mount backend -> filesystem operation dispatcher -> per-object concurrency and namespace coordinator -> before-image capture and durable operation journal -> backing filesystem -> KokoB repository. Backing storage and repository must be outside the mount; direct backing writes are unsupported. No claim of process memory or external service rollback.

P0-T1: define backend-neutral operation contracts, stable object identity, path confinement, journal state machine, expected-state checks and bounded capture.
P0-T2: Linux FUSE prototype using existing libfuse interface; read-only mount first, then controlled write support. Do not claim transparent capture until actual mount integration exists.
P0-T3: capture before first destructive mutation, including truncate-on-open, write, unlink, rename-overwrite, and metadata changes; serialize conflicting operations. Unsupported hardlinks, mmap/writeback, fallocate and other mutation paths must fail closed until supported. Define handle lifetime and rename semantics.
P0-T4: durable before-image and intent before backing mutation, reconcile uncertain outcomes, explicit checkpoint barriers and verified recovery. Per-operation durability does not imply multi-file atomicity.
P0-T5: integration and crash tests with unmodified tools, concurrent handles, atomic-save patterns, large files, cache behavior and direct backing access restrictions. Measure latency, throughput and storage amplification.
P1-T6: session timeline, operation grouping, checkpoint references, retention planning (no destructive pruning without separate approval).
P1-T7: macOS backend feasibility (macFUSE/FSKit) and Windows backend feasibility (WinFsp); platform-specific guarantees.
P2-T8: GUI, optional application adapters and agent integration.

Existing Python implementation is a prototype/reference, not the final transparent runtime. Prefer Zig dispatcher and public KokoB SDK; platform bindings may use C ABI. Linux first is an implementation choice, not a claim of cross-platform support. No build/test performed for this documentation change.


## Native runtime boundary

BState is application-neutral state versioning infrastructure. No IDE, agent, source-control or application-specific behavior belongs in its runtime. Filesystem is the first state adapter, not the universal state model. Zig owns state semantics and repository integration; C is limited to native OS/ABI bindings. Python is reference and test tooling only.

Experimental Linux mount now has existing-file write and truncate callbacks, descriptor staging, native revision capture and durable intent publication. Canonical existing backing, mountpoint, store and journal directories must be pairwise disjoint; mountpoint must be empty. This is startup validation, not protection against hostile concurrent directory changes or bind-mount aliases. Direct backing mutations remain unsupported. Nonempty journals currently block restart. Create, unlink, rename, append, truncate-on-open, metadata fidelity, recovery and crash verification remain open. No build or mount verification has been performed for this batch.
