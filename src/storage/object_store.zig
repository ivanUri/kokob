const std = @import("std");
const Allocator = std.mem.Allocator;
const hash = @import("../core/hash.zig");
const layout = @import("layout.zig");

pub const max_object_bytes = 1024 * 1024 * 1024;

pub fn objectPath(allocator: Allocator, root: []const u8, digest: []const u8) ![]u8 {
    if (digest.len != 64) return error.InvalidDigest;
    for (digest) |c| {
        const valid = (c >= '0' and c <= '9') or (c >= 'a' and c <= 'f');
        if (!valid) return error.InvalidDigest;
    }
    return try allocator.print("{s}/objects/{s}/{s}", .{ root, digest[0..2], digest });
}

/// Store immutable full objects. Exact duplicate payloads share one object.
pub fn put(allocator: Allocator, io: std.Io, root: []const u8, data: []const u8) ![64]u8 {
    const digest = hash.sha256Hex(data);
    const target = try objectPath(allocator, root, &digest);
    defer allocator.free(target);
    const parent = try allocator.print("{s}/objects/{s}", .{ root, digest[0..2] });
    defer allocator.free(parent);
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, parent);

    cwd.writeFile(io, .{
        .sub_path = target,
        .data = data,
        .flags = .{ .exclusive = true },
    }) catch |err| switch (err) {
        error.PathAlreadyExists => {
            // Never commit a reference to a partial blob left by a failed write.
            try verify(allocator, io, root, &digest);
        },
        else => return err,
    };
    // WAL Commit must never become durable before the referenced immutable blob.
    const file = try cwd.openFile(io, target, .{ .mode = .read_write });
    defer file.close(io);
    try file.sync(io);
    return digest;
}

pub fn get(allocator: Allocator, io: std.Io, root: []const u8, digest: []const u8) ![]u8 {
    const p = try objectPath(allocator, root, digest);
    defer allocator.free(p);
    return try std.Io.Dir.cwd().readFileAlloc(io, p, allocator, .limited(max_object_bytes));
}

pub fn verify(allocator: Allocator, io: std.Io, root: []const u8, digest: []const u8) !void {
    const data = try get(allocator, io, root, digest);
    defer allocator.free(data);
    const actual = hash.sha256Hex(data);
    if (!std.mem.eql(u8, &actual, digest)) return error.IntegrityCheckFailed;
}
