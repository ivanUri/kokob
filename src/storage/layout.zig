const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn path(allocator: Allocator, root: []const u8, relative: []const u8) ![]u8 {
    return try allocator.print("{s}/{s}", .{ root, relative });
}

pub fn ensure(io: std.Io, root: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, root);
    inline for (.{ "objects", "state", "snapshots", "tmp" }) |part| {
        const p = try std.fmt.allocPrint(std.heap.page_allocator, "{s}/{s}", .{ root, part });
        defer std.heap.page_allocator.free(p);
        try cwd.createDirPath(io, p);
    }

    const working = try std.fmt.allocPrint(std.heap.page_allocator, "{s}/state/working.manifest", .{root});
    defer std.heap.page_allocator.free(working);
    cwd.access(io, working, .{ .read = true }) catch |err| switch (err) {
        error.FileNotFound => try cwd.writeFile(io, .{ .sub_path = working, .data = "" }),
        else => return err,
    };
}
