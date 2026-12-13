# Phase 13 - Windows full system verification

Status: **PARTIAL**  
Tested commit: `ff2339758bb04deb84e2e2ed2943076cbc9e4847`  
Branch: `hardening/correctness-recovery`

| Case | Status | Exit | Seconds |
|---|---:|---:|---:|
| architecture_guard | PASS | 0 | 0.112 |
| core_debug_build | PASS | 0 | 0.094 |
| core_releasefast_build | PASS | 0 | 0.122 |
| core_releasesafe_build | PASS | 0 | 0.126 |
| core_unit_tests | PASS | 0 | 0.097 |
| core_zstd_build | BLOCKED | 1 | 0.077 |
| core_zstd_tests | BLOCKED | 1 | 0.078 |
| c_abi_build | PASS | 0 | 0.141 |
| c_abi_link | PASS | 0 | 0.122 |
| c_abi_runtime | PASS | 0 | 0.031 |
| bstate_native_build | PASS | 0 | 0.122 |
| bstate_native_tests | PASS | 0 | 0.095 |
| research_reclamation | PASS | 0 | 0.04 |
| research_similarity | PASS | 0 | 0.039 |
| research_dependency | PASS | 0 | 0.039 |
| research_metadata_reclamation | PASS | 0 | 0.305 |
| research_incremental | PASS | 0 | 0.254 |
| sdk_basic_example | PASS | 0 | 0.118 |
| sdk_artifact_example | PASS | 0 | 0.119 |
| sdk_state_example | PASS | 0 | 0.141 |
| a7_bundle_maintenance | PASS | 0 | 0.444 |
| bstate_benchmark_smoke | PASS | 0 | 0.773 |
| bstate_longrun_smoke | PASS | 0 | 5.077 |
| windows_filesystem_native | PASS | 0 | 0.619 |
| windows_concurrency_lock | PASS | 0 | 5.458 |
| windows_process_crash_reopen | PASS | 0 | 1.109 |
| windows_mcp_stdio_e2e | PASS | 0 | 0.393 |
| native_verifier | BLOCKED | 1 | 6.308 |
| system_benchmark_smoke | BLOCKED | 1 | 0.08 |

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
    "free_bytes":  45312020480,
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
