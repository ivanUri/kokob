# Phase 11 — Codex CLI and BState integration trial

Status: PASS for disposable read-only integration.

## Implementation

- Added [`bstate/codex.py`](../../bstate/codex.py), a no-shell-interpolation
  wrapper around the installed `codex` executable.
- The wrapper delegates to `bstate/session.py`, which records durable before
  and after checkpoints, a session journal and a workspace diff.
- Added a regression test for argument-vector construction.
- `Store.ensure()` now accepts an explicitly created empty store directory but
  still fails closed for non-empty uninitialized stores.
- Global `/Users/huydev/.codex/config.toml` and `hooks.json` were not changed.

## Verification

- Codex executable: `codex-cli 0.177.3`.
- `KOKOB_BIN=.../zig-out/bin/kokob python3 -m unittest discover -v` in `bstate`:
  **12/12 passed**.
- `python3 scripts/check-architecture.py`: **0 violations**.
- End-to-end disposable trial:
  - Codex command: `codex exec --sandbox read-only --skip-git-repo-check --ephemeral --json`.
  - Prompt result: `CODEX_BSTATE_OK`.
  - BState session result: exit code `0`, status `completed`.
  - Before/after checkpoint: both completed.
  - Workspace diff: added `[]`, deleted `[]`, modified `[]`.

The trial proves wrapper integration only. It does not claim automatic
checkpointing for every Codex Desktop session, global hook installation, Linux
durability or production BState mount support.
