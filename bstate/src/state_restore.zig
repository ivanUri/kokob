const std = @import("std");
const runtime = @import("runtime.zig");
const state_load = @import("state_load.zig");

/// Sink owns path confinement, exclusive staging and publication. A failure
/// aborts the sink; no claim of filesystem-wide atomicity is made.
pub fn restore(a: std.mem.Allocator, rt: *runtime.Runtime, name: []const u8, sink: anytype) !void {
    const parsed = try state_load.load(a, rt, name);
    defer parsed.deinit();
    try sink.begin();
    errdefer sink.abort();
    for (parsed.value.entries) |entry| {
        const output = try sink.stagePath(entry.key);
        defer sink.freePath(output);
        try rt.exportVerified(a, entry.key, entry.revision, entry.sha256, output);
        try sink.verify(entry.key, output, entry.sha256);
    }
    try sink.commit();
}
