# Language and compiler comparison

Zig remains justified for the portable Core: it exposes allocation and I/O boundaries, has a native build/test path, and already produces the verified Windows binaries. The repository has no equivalent C/C++/Rust kernel benchmark with identical semantics, flags, target features and safety behavior; therefore no language superiority claim is made.

The authoritative optimization order is architectural first: eliminate scans and copies, improve data structures, reduce I/O and barriers, then inspect generated code and consider SIMD. Assembly or a foreign kernel is justified only after cycles/byte and disassembly show a material compiler gap. Representative disassembly, hardware counters, FFI overhead and code-size comparisons are unavailable in this batch.
