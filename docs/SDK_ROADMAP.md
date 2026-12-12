# KokoB multi-language SDK roadmap

Status: planned, not implemented by this document. Independent of the storage efficiency queue in NEXT_WORK.md.

## Architecture

One Zig storage engine, multiple language bindings. Inspired by the native-client/binding separation used by TigerBeetle and SQLite, without adopting a client/server architecture for KokoB. KokoB remains embedded and domain-neutral.

```text
Rust / Go / Python / Node.js / C / C++
                 |
          Public C ABI
                 |
          Zig public SDK
                 |
          KokoB Core (Zig)
                 |
          Persistent storage
```

Native Zig users call the Zig SDK directly. Bindings must not reimplement storage, hashing, versioning, WAL, compression, recovery or retention. Application semantics remain outside Core.

## Current baseline

Existing Zig SDK and stateless C ABI identity/status/version helpers. C ABI build/link/run passed in user-supplied verification at 9413e41. Full runtime store handles and language bindings remain pending; the existing C ABI smoke test does not establish runtime ABI completeness.

## Proposed repository layout

Retain existing Core, SDK and build paths; add binding directories only when implemented.

```text
include/kokob.h
clients/rust/
clients/go/
clients/python/
clients/node/
examples/
docs/SDK_ROADMAP.md
```

## Implementation queue

| ID | Priority | Deliverable |
|---|---|---|
| SDK1 | P0 | Audit public Zig SDK; define stable runtime C ABI contract and capability/version negotiation. |
| SDK2 | P0 | Opaque store handles, open/read-only/checked close, allocator ownership, bounded buffers, stable error codes and panic containment policy. |
| SDK3 | P0 | Content put/get/range, revisions, snapshots, batch operations, verification and maintenance through public contracts. |
| SDK4 | P0 | ABI conformance tests, lifecycle and allocation failure tests, C integration example, static/shared library builds and symbol audit. |
| SDK5 | P1 | Python package using native ABI; context managers, bytes and typed exceptions; no CLI subprocess dependency. |
| SDK6 | P1 | Rust crate: raw sys layer and safe RAII wrapper; explicit ownership and thread-safety guarantees. |
| SDK7 | P1 | Go module: cgo wrapper, explicit Close, byte ownership and error mapping; document native build requirements. |
| SDK8 | P1 | Node.js package: N-API binding, asynchronous blocking I/O strategy, buffer lifetime and cleanup. |
| SDK9 | P1 | Cross-language conformance corpus, packaging, release artifacts and platform matrix. |
| SDK10 | P2 | Evaluate Java/.NET bindings based on demand; C++ RAII convenience wrapper if useful. |

## ABI invariants and acceptance

- Explicit ABI version independent of on-disk format; document supported compatibility and migration policy before public release.
- Opaque handles, fixed-width integer fields, pointer/length pairs, documented ownership and matching free functions. No Zig-specific types across ABI.
- Validate inputs, lengths and lifecycle; no exceptions or unwinding across ABI. Define behavior for invalid handles and concurrent use; do not promise thread safety before verification.
- Preserve current single-writer/shared-reader locking and checked close semantics. Do not bypass durability, integrity or recovery checks.
- No application-specific API in Core. Bindings call public contracts, never private storage modules.
- Cross-language tests must verify identical logical identities and restored bytes, error mapping, resource cleanup, reopen and interoperability on supported platforms.
- Package native libraries with explicit OS/architecture support and reproducible release checks. Initial platform candidates: Linux, macOS and Windows; claim support only after verification.

## Sequencing

Complete SDK1–4 before publishing language bindings. SDK5–8 may proceed independently after the runtime ABI is verified. SDK9 gates public package releases. Keep SDK work separate from SE11–20 and avoid premature ABI freezes while Core contracts evolve. No implementation, build or tests performed for this documentation change.
