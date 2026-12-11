const std = @import("std");
const Allocator = std.mem.Allocator;
const cwd = std.fs.cwd();

pub fn path(allocator: Allocator, root: []const u8, relative: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, "{s}/{s}", .{ root, relative });
}

pub fn ensure(allocator: Allocator, root: []const u8) !void {
    try cwd.makePath(root);
    inline for (.{ "objects", "state", "snapshots", "tmp" }) |part| {
        const p = try path(allocator, root, part);
        defer allocator.free(p);
        try cwd.makePath(p);
    }

    const working = try path(allocator, root, "state/working.manifest");
    defer allocator.free(working);
    cwd.access(working, .{}) catch {
        try cwd.writeFile(.{ .sub_path = working, .data = "" });
    };
}
