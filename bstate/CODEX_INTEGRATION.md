# Codex CLI integration

`codex.py` is a safe wrapper around the installed Codex CLI. It delegates the
whole command to `session.py`, so BState creates a durable before checkpoint,
runs Codex without shell interpolation, creates an after checkpoint and prints
the session journal plus the workspace diff.

The wrapper does not modify global Codex configuration and does not expose the
BState store as a production Core format. The default BState store is a sibling
of the workspace (`<workspace>.bstate-codex-store`); pass `--store` to choose a
different disjoint directory.

Build KokoB first, then run:

```sh
zig build
python3 bstate/codex.py \
  --workspace "$PWD" \
  --store /tmp/kokob-codex-bstate-store \
  -- exec --cd "$PWD" --sandbox read-only --skip-git-repo-check \
  "Inspect the workspace and respond with exactly CODEX_BSTATE_OK; do not modify files."
```

For a mutating Codex trial, use a disposable workspace and a disposable store.
Do not point the store inside the workspace: BState rejects overlapping paths.

## Optional MCP profile

`mcp_server.py` exposes only explicit checkpoint, diff, status and integrity
verify tools. It has no restore, deletion, retention or arbitrary-command tool.
Register it in a project-scoped Codex profile (do not add it to the global
profile):

```toml
[mcp_servers.bstate]
command = "/opt/homebrew/bin/python3"
args = ["/ABSOLUTE/PATH/kokob/bstate/mcp_server.py"]

[mcp_servers.bstate.env]
KOKOB_BIN = "/ABSOLUTE/PATH/kokob/zig-out/bin/kokob"
```

Run Codex with `codex --profile kokob ...`. Non-interactive MCP calls require
Codex approval routing; use `--approve-for-me` only for a disposable,
reviewed workspace. `approval_policy="never"` intentionally fails closed for
MCP tool calls.
