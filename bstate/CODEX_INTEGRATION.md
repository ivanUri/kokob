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
  -- codex exec --cd "$PWD" --sandbox read-only --skip-git-repo-check \
  "Inspect the workspace and respond with exactly CODEX_BSTATE_OK; do not modify files."
```

For a mutating Codex trial, use a disposable workspace and a disposable store.
Do not point the store inside the workspace: BState rejects overlapping paths.
