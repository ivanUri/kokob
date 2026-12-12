const std = @import("std");
const kokob = @import("kokob");
const runtime = @import("runtime.zig");
const loader = @import("state_load.zig");

pub fn set(a: std.mem.Allocator, rt: *runtime.Runtime, name: []const u8, snapshot: []const u8, expected: ?kokob.ids.SnapshotId) !void {
    const current = try rt.store.resolveTag(rt.namespace, name);
    if (current) |target| {
        switch (target) {
            .snapshot => |id| {
                if (expected == null or !std.meta.eql(id, expected.?)) return error.ReferenceConflict;
            },
            else => return error.ReferenceConflict,
        }
    } else if (expected != null) return error.ReferenceConflict;
    const parsed = try loader.load(a, rt, snapshot);
    defer parsed.deinit();
    try rt.store.tag(rt.namespace, name, .{ .snapshot = kokob.Store.snapshotId(rt.namespace, snapshot) });
}
