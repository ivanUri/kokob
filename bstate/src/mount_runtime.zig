const std = @import("std");
const runtime = @import("runtime.zig");
const writer = @import("write_backend.zig");

pub const Context = struct {
    allocator: std.mem.Allocator,
    rt: runtime.Runtime,
    journal_fd: c_int,
    fenced: bool = false,
};

// Single-threaded FUSE callbacks only. C owns staging descriptors and names.
// All strings must be NUL terminated; stage path must identify stage_fd.
export fn bstate_mutate(ctx: *Context, id: [*:0]const u8, key: [*:0]const u8,
    stage_path: [*:0]const u8, stage_fd: c_int, source_fd: c_int,
    data: ?[*]const u8, len: usize, offset: i64, truncate: c_int) c_int {
    if (ctx.fenced or offset < 0 or len > 1024 * 1024) return -5;
    const action: writer.Action = if (truncate != 0)
        .{ .truncate = offset }
    else
        .{ .write = .{ .bytes = if (data) |p| p[0..len] else return -22, .offset = offset } };
    const n = writer.execute(ctx.allocator, &ctx.rt, ctx.journal_fd,
        std.mem.span(id), std.mem.span(key), std.mem.span(stage_path),
        stage_fd, source_fd, action, &ctx.fenced) catch return -5;
    return @intCast(n);
}

export fn bstate_validate_completed(ctx: *Context, name: [*:0]const u8, data: [*]const u8, len: usize) c_int {
    @import("journal.zig").verifyCompleted(&ctx.rt, ctx.allocator, std.mem.span(name), data[0..len]) catch return -1;
    return 0;
}
