# Phase 13 - Windows full system verification

Status: **PARTIAL**
Tested commit: `bac1498de0e3330a85152dbab739c6c6273e909d`
Branch: `hardening/correctness-recovery`

| Case | Status | Exit | Seconds |
|---|---:|---:|---:|
| architecture_guard | PASS | 0 | 0.114 |
| core_debug_build | PASS | 0 | 0.092 |
| core_releasefast_build | PASS | 0 | 0.134 |
| core_releasesafe_build | PASS | 0 | 0.143 |
| core_unit_tests | PASS | 0 | 0.092 |
| core_zstd_build | BLOCKED | 1 | 0.074 |
| core_zstd_tests | BLOCKED | 1 | 0.075 |
| c_abi_build | PASS | 0 | 0.139 |
| c_abi_link | PASS | 0 | 0.123 |
| c_abi_runtime | PASS | 0 | 0.039 |
| bstate_native_build | PASS | 0 | 0.121 |
| bstate_native_tests | PASS | 0 | 0.093 |
| research_reclamation | PASS | 0 | 0.041 |
| research_similarity | PASS | 0 | 0.039 |
| research_dependency | PASS | 0 | 0.038 |
| research_metadata_reclamation | PASS | 0 | 0.26 |
| research_incremental | PASS | 0 | 0.26 |
| sdk_basic_example | PASS | 0 | 0.149 |
| sdk_artifact_example | PASS | 0 | 0.142 |
| sdk_state_example | PASS | 0 | 0.156 |
| a7_bundle_maintenance | PASS | 0 | 0.419 |
| bstate_benchmark_smoke | PASS | 0 | 0.45 |
| bstate_longrun_smoke | PASS | 0 | 2.12 |
| windows_filesystem_native | PASS | 0 | 0.603 |
| windows_concurrency_lock | PASS | 0 | 5.455 |
| windows_process_crash_reopen | PASS | 0 | 1.069 |
| windows_mcp_stdio_e2e | PASS | 0 | 0.331 |
| native_verifier | BLOCKED | 1 | 4.472 |
| system_benchmark_smoke | BLOCKED | 1 | 0.078 |

Summary: PASS=25, FAIL=0, BLOCKED=4, SKIPPED=0

## Environment

```json
{
    "os":  "Microsoft Windows 10 Pro",
    "os_version":  "10.0.19045",
    "os_build":  "19045",
    "architecture":  "64-bit",
    "cpu":  "AMD Ryzen 9 5900X 12-Core Processor",
    "logical_processors":  24,
    "ram_bytes":  34264625152,
    "filesystem":  "NTFS",
    "free_bytes":  44208848896,
    "zig":  "0.17.1",
    "python":  "Python 3.11.9",
    "powershell":  "5.1.19041.6456",
    "git":  "git version 2.56.0.windows.1",
    "codex":  "codex-cli 0.177.0-alpha.2.1",
    "administrator":  false,
    "cl_in_path":  false,
    "cmake_in_path":  false
}
```

## Known limitations

- Zstd dependency is not installed on this host
- Linux crash/power-loss matrix is not a native Windows PASS
- Process-kill tests do not prove OS crash or physical power-loss durability
- No Desktop Codex hook was claimed
