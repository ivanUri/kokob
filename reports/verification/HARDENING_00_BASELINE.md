# KokoB & BState verification

Status: **FAIL**

Commit: `fc3117b5da9fcc15acb6a698f863ec7a61f8e3b0`
Profile: `correctness`

| Case | Status | Seconds | Exit |
|---|---|---:|---:|
| `architecture_guard` | PASS | 0.103 | 0 |
| `core_debug_build` | PASS | 0.114 | 0 |
| `core_release_build` | PASS | 26.715 | 0 |
| `core_unit_tests` | PASS | 0.091 | 0 |
| `zstd_build` | FAIL | 0.078 | 1 |
| `zstd_unit_tests` | FAIL | 0.081 | 1 |
| `research_reclamation` | PASS | 0.046 | 0 |
| `research_incremental` | PASS | 0.251 | 0 |
| `research_similarity` | PASS | 0.037 | 0 |
| `research_dependency` | PASS | 0.036 | 0 |
| `research_metadata_reclamation` | PASS | 0.259 | 0 |
| `bstate_native_build` | PASS | 0.137 | 0 |
| `bstate_native_tests` | PASS | 0.091 | 0 |

Blocked cases are reported as BLOCKED and are excluded from PASS claims.
