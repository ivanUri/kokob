# BState

Application-neutral state versioning runtime built on the public KokoB SDK.
Zig owns state semantics; platform bindings provide filesystem access.
The filesystem is the first adapter, not the universal state model.

## Native build

From this directory: `zig build`. Linux experimental mount: `zig build -Dfuse=true` (libfuse3 required).
Native tests: `zig build test`.

Current verification on commit `e72e753` also covers a disposable native
checkpoint/list/inspect/fresh-restore workflow with independent SHA-256 matches,
plus a 32-file two-round benchmark using the native helper. Native sessions,
mount crash testing and cross-platform durability remain separate gates.

## Native CLI and integration entrypoints

The runtime, integration entrypoints and BState tests are Zig executables.
There is no Python runtime under bstate.
Build outputs include bstate-mcp, bstate-session, bstate-codex, bstate-agent and
bstate-benchmark in addition to the bstate CLI.

```text
bstate capture-staged STORE KEY FILE
bstate checkpoint-staged STORE NAME JSON --immutable-staging
bstate checkpoint STORE NAME SOURCE STAGING --trusted-quiescent
bstate verify-revision STORE KEY REVISION SHA256
bstate export-revision STORE KEY REVISION SHA256 OUTPUT
bstate history STORE KEY
bstate head STORE KEY
bstate refs STORE
bstate ref-set STORE NAME SNAPSHOT --create
bstate ref-set STORE NAME SNAPSHOT EXPECTED_ID
bstate list STORE
bstate inspect STORE SNAPSHOT
bstate diff STORE BEFORE AFTER
bstate restore STORE SNAPSHOT DESTINATION
```

The cross-platform workspace sidecar runs an arbitrary argv command with a
before/after checkpoint and can write the final report to a controller-owned
file. It does not invoke a shell, so the controller can use the same contract
on Windows, Linux or macOS:

```text
bstate-agent --store STORE --workspace WORKSPACE --report REPORT.json -- codex exec ...
```

Without `--report`, the report is written to stdout as before. The sidecar is
intentionally separate from the target application; a future controller can
launch it locally, over SSH, as a service, or from a remote agent connection.

Checkpoint JSON is a sorted array of objects with key, staged_path and sha256.
Staging must be private and immutable. Snapshot metadata is bounded by the SDK;
failed publication can leave retained revisions. Verification checks revision
identity and recorded digest, not a fresh full-blob scrub. Export destinations
must be caller-controlled; exclusive publication is not yet guaranteed.

## Migration gates

- Native quiescent filesystem checkpoint CLI uses exclusive staging files, a fresh staging directory and a 1 GiB aggregate budget. All three paths must be canonical absolute POSIX paths under trusted private parents, with no symlink aliases or concurrent writers. Layout checks are lexical, not an alias or mount security boundary. No atomic filesystem snapshot. Cleanup is best effort.
- Fresh-directory restore CLI implemented for trusted destinations; hostile path races, durable publication, rollback/recovery remain pending. Failed restore retains partial output.
- Native snapshot references use SDK tags with expected-target guards. Legacy sidecar history is not migrated; native reference history is pending.
- Native sessions, benchmark and test parity: pending.
- Experimental Linux mount: not production-ready; direct backing mutations
  unsupported; namespace mutations and crash reconciliation incomplete.
- Historical verification reports may mention the removed Python
  implementation. Native Zig tests and executables are now the BState
  correctness path. Do not assume compatibility between legacy and native
  snapshot manifests.
- KokoB Core remains unchanged.

See ARCHITECTURE.md for the design and safety boundaries.
