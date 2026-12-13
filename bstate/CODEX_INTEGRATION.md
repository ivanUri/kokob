# Codex CLI integration

"bstate-codex" is the native Zig wrapper around the installed Codex CLI. It
creates a durable before checkpoint, runs Codex without shell interpolation,
creates an after checkpoint and prints the session result plus workspace diff.
Earlier verification reports may mention the removed Python wrapper; the
native executable is now the only BState Codex runtime path.

The wrapper does not modify global Codex configuration and does not expose the
BState store as a production Core format. The default BState store is a sibling
of the workspace (`<workspace>.bstate-codex-store`); pass `--store` to choose a
different disjoint directory.

Build KokoB first, then run:

```sh
zig build
./bstate/zig-out/bin/bstate-codex \
  --workspace "$PWD" \
  --store /tmp/kokob-codex-bstate-store \
  -- exec --cd "$PWD" --sandbox read-only --skip-git-repo-check \
  "Inspect the workspace and respond with exactly CODEX_BSTATE_OK; do not modify files."
```

For a mutating Codex trial, use a disposable workspace and a disposable store.
Do not point the store inside the workspace: BState rejects overlapping paths.

## Optional MCP profile

"bstate-mcp" exposes only explicit checkpoint, diff, status and integrity verify
tools. It has no restore, deletion, retention or arbitrary-command tool.
Register it in a project-scoped Codex profile (do not add it to the global
profile):

```toml
[mcp_servers.bstate]
command = "/ABSOLUTE/PATH/kokob/bstate/zig-out/bin/bstate-mcp"
args = []

[mcp_servers.bstate.env]
KOKOB_BIN = "/ABSOLUTE/PATH/kokob/zig-out/bin/kokob"
```

Run Codex with `codex --profile kokob ...`. Non-interactive MCP calls require
Codex approval routing; use `--approve-for-me` only for a disposable,
reviewed workspace. `approval_policy="never"` intentionally fails closed for
MCP tool calls.
