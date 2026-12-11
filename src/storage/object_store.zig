const std = @import("std");
const Allocator = std.mem.Allocator;
const hash = @import("../core/hash.zig");
const layout = @import("layout.zig");
const durability = @import("durability.zig");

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
    if (data.len > max_object_bytes) return error.ObjectTooLarge;
    const digest = hash.sha256Hex(data);
    const target = try objectPath(allocator, root, &digest);
    defer allocator.free(target);
    const parent = try allocator.print("{s}/objects/{s}", .{ root, digest[0..2] });
    defer allocator.free(parent);
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, parent);
    durability.syncParentDirectory(allocator, parent) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };

    // Publish immutable objects atomically: readers never observe a partial blob.
    var atomic = try cwd.createFileAtomic(io, target, .{ .replace = false, .make_path = true });
    defer atomic.deinit(io);
    @import("crash_hook.zig").hit("blob-before-write");
    try atomic.file.writePositionalAll(io, data, 0);
    @import("crash_hook.zig").hit("blob-written");
    try atomic.file.sync(io);
    @import("crash_hook.zig").hit("blob-synced");
    atomic.link(io) catch |err| switch (err) {
        error.PathAlreadyExists => {
            try verify(allocator, io, root, &digest);
            const existing = try cwd.openFile(io, target, .{ .mode = .read_write });
            defer existing.close(io);
            try existing.sync(io);
        },
        else => return err,
    };
    @import("crash_hook.zig").hit("blob-linked");
    durability.syncParentDirectory(allocator, target) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
    // The object file and its directory entry are durable before a WAL transaction can reference it.
    @import("crash_hook.zig").hit("blob-directory-synced");
    return digest;
}

pub fn get(allocator: Allocator, io: std.Io, root: []const u8, digest: []const u8) ![]u8 {
    const p = try objectPath(allocator, root, digest);
    defer allocator.free(p);
    return try std.Io.Dir.cwd().readFileAlloc(io, p, allocator, .limited(max_object_bytes));
}

pub fn verify(allocator: Allocator, io: std.Io, root: []const u8, digest: []const u8) !void {
    const path = try objectPath(allocator, root, digest);
    defer allocator.free(path);
    const file = try std.Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    const size = (try file.stat(io)).size;
    if (size > max_object_bytes) return error.ObjectTooLarge;
    var buffer: [64 * 1024]u8 = undefined;
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    var offset: u64 = 0;
    while (offset < size) {
        const count: usize = @intCast(@min(size - offset, buffer.len));
        if (try file.readPositionalAll(io, buffer[0..count], offset) != count) return error.IntegrityCheckFailed;
        hasher.update(buffer[0..count]);
        offset += count;
    }
    var raw: [32]u8 = undefined;
    hasher.final(&raw);
    const actual = std.fmt.bytesToHex(raw, .lower);
    if (!std.mem.eql(u8, &actual, digest)) return error.IntegrityCheckFailed;
}
