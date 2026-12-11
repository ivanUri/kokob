const std = @import("std");
const Allocator = std.mem.Allocator;
const cwd = std.fs.cwd();
const hash = @import("../core/hash.zig");
const layout = @import("layout.zig");

pub const max_object_bytes = 1024 * 1024 * 1024;

pub fn objectPath(allocator: Allocator, root: []const u8, digest: []const u8) ![]u8 {
    if (digest.len != 64) return error.InvalidDigest;
    for (digest) |c| {
        const valid = (c >= '0' and c <= '9') or (c >= 'a' and c <= 'f');
        if (!valid) return error.InvalidDigest;
    }
    const relative = try std.fmt.allocPrint(allocator, "objects/{s}/{s}", .{ digest[0..2], digest });
    defer allocator.free(relative);
    return layout.path(allocator, root, relative);
}

/// Store immutable full objects. Exact duplicate payloads share one object.
pub fn put(allocator: Allocator, root: []const u8, data: []const u8) ![64]u8 {
    const digest = hash.sha256Hex(data);
    const target = try objectPath(allocator, root, &digest);
    defer allocator.free(target);
    const parent = try std.fmt.allocPrint(allocator, "{s}/objects/{s}", .{ root, digest[0..2] });
    defer allocator.free(parent);
    try cwd.makePath(parent);

    cwd.access(target, .{}) catch {
        try cwd.writeFile(.{ .sub_path = target, .data = data, .flags = .{ .exclusive = true } });
    };
    return digest;
}

pub fn get(allocator: Allocator, root: []const u8, digest: []const u8) ![]u8 {
    const p = try objectPath(allocator, root, digest);
    defer allocator.free(p);
    return cwd.readFileAlloc(allocator, p, max_object_bytes);
}

pub fn verify(allocator: Allocator, root: []const u8, digest: []const u8) !void {
    const data = try get(allocator, root, digest);
    defer allocator.free(data);
    const actual = hash.sha256Hex(data);
    if (!std.mem.eql(u8, &actual, digest)) return error.IntegrityCheckFailed;
}
