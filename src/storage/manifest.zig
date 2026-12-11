const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("layout.zig");

pub const max_manifest_bytes = 64 * 1024 * 1024;

pub fn read(allocator: Allocator, io: std.Io, root: []const u8, relative: []const u8) ![]u8 {
    const p = try layout.path(allocator, root, relative);
    defer allocator.free(p);
    return std.Io.Dir.cwd().readFileAlloc(io, p, allocator, .limited(max_manifest_bytes)) catch |err| switch (err) {
        error.FileNotFound => try allocator.dupe(u8, ""),
        else => return err,
    };
}

pub fn write(io: std.Io, root: []const u8, relative: []const u8, data: []const u8) !void {
    const allocator = std.heap.page_allocator;
    const p = try layout.path(allocator, root, relative);
    defer allocator.free(p);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = p, .data = data });
}

pub fn upsert(allocator: Allocator, source: []const u8, key: []const u8, digest: []const u8) ![]u8 {
    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(allocator);
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const tab = std.mem.indexOfScalar(u8, line, '\t') orelse return error.InvalidManifest;
        if (!std.mem.eql(u8, line[0..tab], key)) {
            try output.appendSlice(allocator, line);
            try output.append(allocator, '\n');
        }
    }
    try output.appendSlice(allocator, key);
    try output.append(allocator, '\t');
    try output.appendSlice(allocator, digest);
    try output.append(allocator, '\n');
    return try output.toOwnedSlice(allocator);
}

pub fn find(source: []const u8, key: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |line| {
        const tab = std.mem.indexOfScalar(u8, line, '\t') orelse continue;
        if (std.mem.eql(u8, line[0..tab], key)) return line[tab + 1 ..];
    }
    return null;
}

test "upsert replaces an existing key" {
    const a = std.testing.allocator;
    const first = try upsert(a, "", "page", "abc");
    defer a.free(first);
    const second = try upsert(a, first, "page", "def");
    defer a.free(second);
    try std.testing.expectEqualStrings("page\tdef\n", second);
}
