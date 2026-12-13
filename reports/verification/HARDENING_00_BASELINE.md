# KokoB & BState verification

Status: **FAIL**

Commit: `5bfb9f15a64a49ff8a6f5a01f2a6447737117493`
Profile: `correctness`

| Case | Status | Seconds | Exit |
|---|---|---:|---:|
| `architecture_guard` | PASS | 0.100 | 0 |
| `core_debug_build` | PASS | 4.587 | 0 |
| `core_release_build` | PASS | 26.780 | 0 |
| `core_unit_tests` | PASS | 0.092 | 0 |
| `zstd_build` | FAIL | 0.073 | 1 |
| `zstd_unit_tests` | FAIL | 0.071 | 1 |
| `research_reclamation` | PASS | 0.050 | 0 |
| `research_incremental` | PASS | 0.262 | 0 |
| `research_similarity` | PASS | 0.050 | 0 |
| `research_dependency` | PASS | 0.051 | 0 |
| `research_metadata_reclamation` | PASS | 0.302 | 0 |
| `bstate_native_build` | PASS | 4.860 | 0 |
| `bstate_native_tests` | PASS | 0.118 | 0 |

Blocked cases are reported as BLOCKED and are excluded from PASS claims.
