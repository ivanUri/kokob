# Next.js integration case

The fixture is now a Next.js App Router site named `codex-bstate-next-orders`.
It contains an order operations dashboard with responsive CSS, a status
filter, a small order service, tests, and a reproducible `package-lock.json`.

The integration runner installs the dependencies into the disposable workspace
before BState captures the initial snapshot. This intentionally exercises a
large `node_modules` tree as ordinary workspace data. It then lets Codex add a
search box that combines with the existing status filter, runs the tests and
`next build`, captures the resulting state, and restores the initial snapshot
into a separate directory for SHA-256 comparison.

The previous order-service-only run remains in the ignored `runs/` directory;
new runs should be used for the Next.js measurements.

## Measured run

Run: `runs/20261214-002842-929/`

- BState before capture: 128.046 s
- BState after capture: 8.689 s
- Baseline dependency files captured: 10,927
- Restored dependency files: 10,927
- Codex command: completed with exit code 0
- Application tests: 3/3 passed
- Next.js production build: passed on Next 16.5.1
- Logical source changes: 2 modified files (`app/page.js`, `app/globals.css`)
- Generated build changes: 164 added `.next` files
- Restore verification: source and lockfile SHA-256 matched

The `.next` files appear in the diff because the agent was explicitly asked to
run a production build inside the BState session. They are generated output,
not source changes. The 128-second initial capture is the cost of capturing a
real dependency tree; subsequent captures reuse unchanged revisions.

## Multi-revision monitoring and rollback

Run: `runs/monitoring-20261214-005702-667/`

The same workspace was monitored through three completed agent sessions:

1. Added a marker to `app/page.js` — before capture 104.918 s, after 1.460 s.
2. Changed the dashboard heading in `app/page.js` — before 38.021 s, after 1.572 s.
3. Changed `app/globals.css` — before 37.102 s, after 1.497 s.

The project was then restored to the snapshot after session 1. Rollback checks
passed: the restored `app/page.js` SHA-256 matched revision 1, the session 1
marker remained, the session 2 heading change was absent, and the session 3
CSS marker was absent. Tests passed both before and after rollback.
