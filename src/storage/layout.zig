const std = @import("std");
const Allocator = std.mem.Allocator;
const durability = @import("durability.zig");

pub fn path(allocator: Allocator, root: []const u8, relative: []const u8) ![]u8 {
    return try allocator.print("{s}/{s}", .{ root, relative });
}

pub fn ensure(allocator: Allocator, io: std.Io, root: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, root);
    durability.syncParentDirectory(allocator, root) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
    inline for (.{ "objects", "state", "snapshots", "tmp", "segments" }) |part| {
        const p = try allocator.print("{s}/{s}", .{ root, part });
        defer allocator.free(p);
        try cwd.createDirPath(io, p);
        durability.syncParentDirectory(allocator, p) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
    }

    const working = try allocator.print("{s}/state/working.manifest", .{root});
    defer allocator.free(working);
    cwd.access(io, working, .{ .read = true }) catch |err| switch (err) {
        error.FileNotFound => try cwd.writeFile(io, .{ .sub_path = working, .data = "" }),
        else => return err,
    };
}
