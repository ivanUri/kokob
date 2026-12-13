# Codex + BState integration demo

This demo runs a real non-interactive Codex task inside a disposable Next.js
workspace. BState captures the workspace before and after the agent run,
including the installed `node_modules` tree, reports the changed files, and
then verifies that the before snapshot can restore the workspace.

## Run

From the repository root in PowerShell:

```powershell
.\examples\codex-integration-demo\run-case.ps1
```

To open the fixture manually:

```powershell
cd examples/codex-integration-demo/fixture
npm ci
npm run dev
```

To run the multi-revision monitoring and rollback case:

```powershell
.\examples\codex-integration-demo\run-monitoring-case.ps1
```

The script builds the native BState binaries when Zig is available, copies the
fixture into a new run directory, installs dependencies with `npm ci`, invokes
`codex exec` through `bstate-codex`, runs the Node tests and `next build`, and
prints the session JSON. The run directory is intentionally kept under
`runs/` for inspection and is ignored by Git.

The case models a common coding-agent workflow:

- a Next.js App Router dashboard displays recent orders;
- the fixture includes a realistic dependency tree in `node_modules`;
- Codex is asked to add a searchable, status-filterable order queue;
- BState records the before/after checkpoint and the exact logical file diff;
- the generated `.next` build is verified after the checkpoint.

The Codex CLI must be installed and authenticated. If authentication is not
available, the BState session still records the failed command and the
before/after state, but the report is not an agent-success result.
