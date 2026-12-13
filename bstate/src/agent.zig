const std = @import("std");
const session = @import("session.zig");

/// Cross-platform workspace sidecar.
///
/// The agent deliberately does not interpret shell syntax. The controller
/// supplies an argv vector after `--`, so the same executable works with
/// Codex, npm, Bash, Python or another process on each host OS.
pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 3) return error.InvalidArguments;
    const code = try session.run(init, args);
    if (code != 0) std.process.exit(code);
}
