# KokoB & BState — session lifecycle verification

Status: **PARTIAL**

Commit `66cc8bb` improves BState session classification and adds public-CLI
tests. A session still captures a durable before checkpoint, runs the explicit
command with no shell interpolation, captures an after checkpoint, and emits a
diff. No application-specific side effects are claimed.

## Change

Child exit status is now classified as:

- `completed` for exit code 0;
- `command-failed` for a positive non-zero exit code;
- `command-interrupted` for a signal termination (`returncode < 0`).

The session journal records `exit_code` and `command_interrupted` before the
after checkpoint is published.

## Verification

With `KOKOB_BIN=../zig-out/bin/kokob`, BState Python discovery ran **11/11**:

- successful command: before/after checkpoint and modified-file diff;
- failed command: exit 7, `command-failed`, after checkpoint retained;
- SIGTERM command: exit -15, `command-interrupted`;
- existing path, capture, durability, recovery and reference tests.

Native session/mount crash verification and Linux durability remain open. This
batch does not claim process-kill or power-loss certification.
