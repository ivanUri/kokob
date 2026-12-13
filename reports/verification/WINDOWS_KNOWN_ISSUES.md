# Windows known issues and verification limits

- The optional Zstd dependency is not installed or discoverable by Zig on this host, so `zig build -Dzstd=true`, its tests, and the corresponding nested verifier cases are blocked.
- Windows directory synchronization is unsupported by the current implementation. Verification therefore returns `degraded` (exit 4) even when missing/corrupt/unexpected counts are all zero; maintenance apply and power-loss claims remain gated.
- The machine is not running as administrator and Developer Mode was not detected. Symbolic-link creation was consequently blocked; hard-link behavior passed. Junction/reparse-point behavior was not claimed.
- NTFS rejects the reserved-name and over-260-path probes in this configuration. Those results are recorded as observed rejection, not as unsupported product behavior in every Windows policy configuration.
- The old `scripts/benchmark-system.py` imports the removed Python BState runtime and is intentionally classified as an obsolete harness. Native BState verification and benchmarks were used instead; no Python runtime was restored.
- The P1 100 MiB attempt exposed an unusually slow `put-fixed` small-object tail and was stopped before completion. It is a performance investigation item, not a correctness failure or a fabricated result.
- RSS was not measured on Windows because the existing authoritative probe is Linux-only. Working set is not substituted for peak RSS.
- The process-kill test is not an OS-crash or power-loss test. The Linux persistence matrix remains workflow-dispatch-only and was not run here.
- MSVC `cl.exe` and CMake were not on PATH. The C ABI link test used Zig's Windows compiler/linker and passed; MSVC-specific ABI validation remains open.
- No Codex Desktop hook was available. The native MCP stdio handshake, notification, argument rejection, checkpoint, diff and verify flow passed with Unicode and spaces in the workspace path.
- A scoped Codex CLI profile was created under a temporary `CODEX_HOME`; `codex mcp list --json` showed the BState stdio server, while the real `codex exec` trial was blocked because this environment is not logged in. The user's normal Codex configuration was not used or modified.
- No push to `origin/main` is authorized by this verification because mandatory gates remain blocked/open.
