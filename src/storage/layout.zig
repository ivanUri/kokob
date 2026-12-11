const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn path(allocator: Allocator, root: []const u8, relative: []const u8) ![]u8 {
    return try allocator.print("{s}/{s}", .{ root, relative });
}

pub fn ensure(allocator: Allocator, io: std.Io, root: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, root);
    inline for (.{ "objects", "state", "snapshots", "tmp", "segments" }) |part| {
        const p = try allocator.print("{s}/{s}", .{ root, part });
        defer allocator.free(p);
        try cwd.createDirPath(io, p);
    }

    const working = try allocator.print("{s}/state/working.manifest", .{root});
    defer allocator.free(working);
    cwd.access(io, working, .{ .read = true }) catch |err| switch (err) {
        error.FileNotFound => try cwd.writeFile(io, .{ .sub_path = working, .data = "" }),
        else => return err,
    };
}
