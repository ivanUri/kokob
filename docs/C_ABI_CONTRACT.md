# C ABI contract — v1 identity helpers and future storage binding

Status: stateless implementation present; local build/link/runtime smoke verified on macOS for commit `3f8662a`. Runtime store ABI is design only; no exported storage symbols or header declarations claim availability.

## Current exported ABI
- `kokob_abi_version()` returns major 1. `kokob_abi_features()` returns bits 0 (hash, parse, namespace/object IDs) and 1 (extended identity: hex formatting, snapshot ID, negotiation/status). A caller must link against the new library before calling new symbols; older v1 libraries lack these additive symbols.
- `kokob_abi_compatible(major,required_features)` rejects mismatched major or unknown required bits. No storage feature bit is set.
- Status 0 OK, 1 INVALID_ARGUMENT, 2 INVALID_ID, 3 UNSUPPORTED_ABI. `kokob_status_name` returns static NUL-terminated immutable bytes, no free. Unknown status is UNKNOWN_STATUS.
- Caller owns buffers and provides valid lengths and pointers. Hash accepts null data only with zero length. Identity outputs are fixed binary 16/32-byte arrays; format helper writes exactly 32/64 lowercase hex bytes without trailing NUL. Invalid input does not modify output. No allocation or implicit I/O runtime in these functions. Stateless functions may be invoked independently.
- Golden vectors for namespace "project": b570d5e2c85d7202261c18c9a2ce3e02; object "item" in that namespace: bdf42f749d24ee2833c9baef252be090; snapshot "baseline": 918b26c42853e644ab60d0dd66dd7344. Independently calculated from canonical domain/length-framed SHA-256, not executed ABI tests.

## Proposed full store ABI (not implemented)
Opaque non-copyable store handle, explicit runtime initialization/shutdown or host Io bridge after Zig lifecycle validation. No global mutable runtime by default. Proposed open options struct with ABI version and struct size, flags, read-only and checkpoint settings; reserved fields zero. Open produces a single owned handle; close consumes exactly once; no concurrent calls on same handle. Separate read handles can coexist under shared lock. Writer exclusion matches engine semantics, not MVCC.

Use status + caller-owned output buffers or size-query/copy pairs. No allocator crossing FFI. Metadata and paths length-delimited; never trust NUL termination. Document size bounds and error mapping, including READ_ONLY, NOT_FOUND, BUSY, INVALID_FORMAT, CORRUPT, IO, OOM, LIMIT, UNSUPPORTED_CODEC, RECOVERY_REQUIRED and COMMIT_OUTCOME_UNKNOWN. Numeric codes for future storage errors not finalized. Unknown commit outcome requires close/reopen and explicit verification, not automatic retry. Do not expose borrowed Zig slices or error-set numeric values. Define versioned result structures; ABI feature bit only after implementation and link/runtime tests.

Proposed operations: open/close, put/get with explicit path or bounded byte stream, namespace/revision lookup, paginated enumeration, snapshot/diff/preview, checkpoint and verify. Destructive maintenance must keep existing explicit plan/token gate. Full storage FFI needs verified allocator ownership, std.Io lifetime, platform lock behavior, C linkage, cancellation and fault tests. Rust/Node wrappers remain gated until the contract is implemented and tested.

## Validation
Build with `zig build -Dc-abi=true`, link examples/identity.c against installed library and run on supported platforms; verify golden vectors and invalid buffer cases. The current Phase 0 run performed the build, link and identity runtime smoke on macOS. This does not promote the ABI to a full runtime/store ABI.
