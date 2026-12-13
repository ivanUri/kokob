# Phase 12 — Codex BState MCP integration

Status: PASS for local profile and disposable workspace.

## Implementation

- Added `bstate/mcp_server.py`, a stdio JSON-RPC MCP server.
- Exposed tools are limited to `bstate_status`, `bstate_checkpoint` and
  `bstate_diff`.
- Restore, deletion, retention, arbitrary command execution and production
  Core authority are deliberately not exposed.
- Added protocol/unit tests in `bstate/test_mcp_server.py`.
- Registered a machine-local profile at
  `/Users/huydev/.codex/kokob.config.toml`; global Codex configuration was not
  modified.

## Verification

- BState Python tests with `KOKOB_BIN`: **14/14 passed**.
- Manual MCP initialize/tools/list/status JSON-RPC smoke: **PASS**.
- `codex --profile kokob mcp list/get bstate`: **PASS**.
- Real Codex CLI `0.177.3` trial with `--approve-for-me` in a disposable
  workspace: Codex called `bstate_status`, received `initialized=true`, and
  returned `BSTATE_MCP_OK`.
- The same call with `approval_policy="never"` was rejected by Codex approval
  policy as expected; the server itself was discovered and invoked.

This is an explicit/profile-scoped integration. It does not install automatic
Desktop-session hooks and does not change KokoB durability or BState retention
semantics.
