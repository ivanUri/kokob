const std = @import("std");
const Allocator = std.mem.Allocator;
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
pub const stream_buffer_bytes = 64 * 1024;
pub const FileResult = struct { digest: [64]u8, size: u64, published_new: bool = false };

const Source = union(enum) {
    memory: []const u8,
    file: std.Io.File,

    fn size(self: Source, io: std.Io) !u64 {
        return switch (self) {
            .memory => |bytes| bytes.len,
            .file => |file| (try file.stat(io)).size,
        };
    }

    fn read(self: Source, io: std.Io, buffer: []u8, offset: u64) !void {
        switch (self) {
            .memory => |bytes| {
                const start: usize = @intCast(offset);
                if (start > bytes.len or buffer.len > bytes.len - start) return error.SourceChanged;
                @memcpy(buffer, bytes[start..][0..buffer.len]);
            },
            .file => |file| if (try file.readPositionalAll(io, buffer, offset) != buffer.len) return error.SourceChanged,
        }
    }
};

fn transfer(io: std.Io, source: Source, size: u64, output: ?std.Io.File) ![64]u8 {
    if (size > max_object_bytes) return error.ObjectTooLarge;
    var buffer: [stream_buffer_bytes]u8 = undefined;
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    var offset: u64 = 0;
    while (offset < size) {
        const count: usize = @intCast(@min(size - offset, buffer.len));
        try source.read(io, buffer[0..count], offset);
        hasher.update(buffer[0..count]);
        if (output) |file| try file.writePositionalAll(io, buffer[0..count], offset);
        offset += count;
    }
    if (try source.size(io) != size) return error.SourceChanged;
    var raw: [32]u8 = undefined;
    hasher.final(&raw);
    return std.fmt.bytesToHex(raw, .lower);
}

pub fn put(allocator: Allocator, io: std.Io, root: []const u8, data: []const u8) ![64]u8 {
    return (try putSource(allocator, io, root, .{ .memory = data })).digest;
}

pub fn putFile(allocator: Allocator, io: std.Io, root: []const u8, input_path: []const u8) !FileResult {
    const file = try std.Io.Dir.cwd().openFile(io, input_path, .{});
    defer file.close(io);
    return putSource(allocator, io, root, .{ .file = file });
}

/// The caller owns the already-open, validated source handle.
pub fn putHandle(allocator: Allocator, io: std.Io, root: []const u8, file: std.Io.File) !FileResult {
    return putSource(allocator, io, root, .{ .file = file });
}

fn putSource(allocator: Allocator, io: std.Io, root: []const u8, source: Source) !FileResult {
    const size = try source.size(io);
    const digest = try transfer(io, source, size, null);
    const target = try objectPath(allocator, root, &digest);
    defer allocator.free(target);
    const parent = try allocator.print("{s}/objects/{s}", .{ root, digest[0..2] });
    defer allocator.free(parent);
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, parent);
    durability.syncParentDirectory(allocator, parent) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
    var atomic = try cwd.createFileAtomic(io, target, .{ .replace = false, .make_path = true });
    defer atomic.deinit(io);
    @import("crash_hook.zig").hit("blob-before-write");
    const copied = try transfer(io, source, size, atomic.file);
    if (!std.mem.eql(u8, &digest, &copied)) return error.SourceChanged;
    @import("crash_hook.zig").hit("blob-written");
    try atomic.file.sync(io);
    @import("crash_hook.zig").hit("blob-synced");
    var published_new = true;
    atomic.link(io) catch |err| switch (err) {
        error.PathAlreadyExists => {
            published_new = false;
            const existing = try cwd.openFile(io, target, .{ .mode = .read_write, .allow_directory = false, .follow_symlinks = false });
            defer existing.close(io);
            try verifyFile(io, existing, &digest);
            try existing.sync(io);
        },
        else => return err,
    };
    @import("crash_hook.zig").hit("blob-linked");
    durability.syncParentDirectory(allocator, target) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
    @import("crash_hook.zig").hit("blob-directory-synced");
    return .{ .digest = digest, .size = size, .published_new = published_new };
}

pub fn exportFile(allocator: Allocator, io: std.Io, root: []const u8, digest: []const u8, output_path: []const u8) !void {
    const path = try objectPath(allocator, root, digest);
    defer allocator.free(path);
    const cwd = std.Io.Dir.cwd();
    const file = try cwd.openFile(io, path, .{ .allow_directory = false, .follow_symlinks = false });
    defer file.close(io);
    const source: Source = .{ .file = file };
    var atomic = try cwd.createFileAtomic(io, output_path, .{ .replace = true });
    defer atomic.deinit(io);
    const actual = try transfer(io, source, try source.size(io), atomic.file);
    if (!std.mem.eql(u8, &actual, digest)) return error.IntegrityCheckFailed;
    try atomic.file.sync(io);
    try atomic.replace(io);
    durability.syncParentDirectory(allocator, output_path) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
}

/// Explicit repair: verify the caller's source bytes against the expected
/// logical identity, then atomically replace/create the canonical loose object.
/// The source may not change while this operation runs.
pub fn repairFromHandle(allocator: Allocator, io: std.Io, root: []const u8, digest: []const u8, file: std.Io.File) !void {
    const target = try objectPath(allocator, root, digest);
    defer allocator.free(target);
    const parent = try allocator.print("{s}/objects/{s}", .{ root, digest[0..2] });
    defer allocator.free(parent);
    const objects_dir = try allocator.print("{s}/objects", .{root});
    defer allocator.free(objects_dir);
    var outer = try std.Io.Dir.cwd().openDir(io, objects_dir, .{ .follow_symlinks = false });
    defer outer.close(io);
    const size = (try file.stat(io)).size;
    const source: Source = .{ .file = file };
    const expected = try transfer(io, source, size, null);
    if (!std.mem.eql(u8, &expected, digest)) return error.IntegrityCheckFailed;
    try std.Io.Dir.cwd().createDirPath(io, parent);
    var shard = try outer.openDir(io, digest[0..2], .{ .follow_symlinks = false });
    defer shard.close(io);
    try durability.syncDirectory(allocator, objects_dir);
    // Refuse a non-regular existing target. A corrupt regular object is
    // replaceable, but a directory or symbolic link is not repaired here.
    const existing: ?std.Io.File = shard.openFile(io, digest, .{ .allow_directory = false, .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
    if (existing) |f| f.close(io);
    var atomic = try std.Io.Dir.cwd().createFileAtomic(io, target, .{ .replace = true });
    defer atomic.deinit(io);
    const actual = try transfer(io, source, size, atomic.file);
    if (!std.mem.eql(u8, &actual, digest)) return error.IntegrityCheckFailed;
    try atomic.file.sync(io);
    @import("crash_hook.zig").hit("repair_blob_synced");
    try atomic.replace(io);
    @import("crash_hook.zig").hit("repair_blob_replaced");
    try durability.syncDirectory(allocator, parent);
}

pub fn get(allocator: Allocator, io: std.Io, root: []const u8, digest: []const u8) ![]u8 {
    return getLimited(allocator, io, root, digest, max_object_bytes);
}

pub fn getLimited(allocator: Allocator, io: std.Io, root: []const u8, digest: []const u8, limit: u64) ![]u8 {
    const p = try objectPath(allocator, root, digest);
    defer allocator.free(p);
    const file = try std.Io.Dir.cwd().openFile(io, p, .{ .allow_directory = false, .follow_symlinks = false });
    defer file.close(io);
    const size = (try file.stat(io)).size;
    if (size > limit) return error.ObjectTooLarge;
    const bytes = try allocator.alloc(u8, @intCast(size));
    errdefer allocator.free(bytes);
    if (try file.readPositionalAll(io, bytes, 0) != bytes.len) return error.UnexpectedEndOfFile;
    if ((try file.stat(io)).size != size) return error.IntegrityCheckFailed;
    // Hash the actual returned bytes instead of verifying a prior read.
    const actual = try transfer(io, .{ .memory = bytes }, size, null);
    if (!std.mem.eql(u8, &actual, digest)) return error.IntegrityCheckFailed;
    return bytes;
}

/// Copy only a requested range while authenticating the entire loose object
/// from the same handle. No full-object allocation.
pub fn readRangeVerified(allocator: Allocator, io: std.Io, root: []const u8, digest: []const u8, start: u64, len: usize) ![]u8 {
    const path = try objectPath(allocator, root, digest); defer allocator.free(path);
    const file = try std.Io.Dir.cwd().openFile(io, path, .{ .allow_directory = false, .follow_symlinks = false });
    defer file.close(io);
    const size = (try file.stat(io)).size;
    if (size > max_object_bytes) return error.ObjectTooLarge;
    if (start > size or len > size-start) return error.InvalidRange;
    const out = try allocator.alloc(u8, len); errdefer allocator.free(out);
    const end = start + len;
    var offset: u64 = 0;
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    var buffer: [stream_buffer_bytes]u8 = undefined;
    while (offset < size) {
        const n: usize = @intCast(@min(size-offset, buffer.len));
        if (try file.readPositionalAll(io, buffer[0..n], offset) != n) return error.IntegrityCheckFailed;
        h.update(buffer[0..n]);
        const next = offset+n;
        if (len != 0 and offset < end and next > start) {
            const from = @max(start, offset);
            const to = @min(end, next);
            const count: usize = @intCast(to-from);
            @memcpy(out[@as(usize, @intCast(from-start))..][0..count], buffer[@as(usize, @intCast(from-offset))..][0..count]);
        }
        offset = next;
    }
    if ((try file.stat(io)).size != size) return error.IntegrityCheckFailed;
    var raw: [32]u8 = undefined; h.final(&raw);
    const actual = std.fmt.bytesToHex(raw, .lower);
    if (!std.mem.eql(u8, &actual, digest)) return error.IntegrityCheckFailed;
    return out;
}

pub fn verifyFile(io: std.Io, file: std.Io.File, digest: []const u8) !void {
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
    if ((try file.stat(io)).size != size) return error.IntegrityCheckFailed;
    var raw: [32]u8 = undefined;
    hasher.final(&raw);
    const actual = std.fmt.bytesToHex(raw, .lower);
    if (!std.mem.eql(u8, &actual, digest)) return error.IntegrityCheckFailed;
}

pub fn verify(allocator: Allocator, io: std.Io, root: []const u8, digest: []const u8) !void {
    const path = try objectPath(allocator, root, digest);
    defer allocator.free(path);
    const file = try std.Io.Dir.cwd().openFile(io, path, .{ .allow_directory = false, .follow_symlinks = false });
    defer file.close(io);
    try verifyFile(io, file, digest);
}

/// Re-establish durability of a previously published loose object before a
/// new WAL reference can become durable, including an orphan from a failed put.
pub fn verifyForCommit(allocator: Allocator, io: std.Io, root: []const u8, digest: []const u8) !void {
    const path = try objectPath(allocator, root, digest);
    defer allocator.free(path);
    const file = try std.Io.Dir.cwd().openFile(io, path, .{ .mode = .read_write, .allow_directory = false, .follow_symlinks = false });
    defer file.close(io);
    try verifyFile(io, file, digest);
    try file.sync(io);
    durability.syncParentDirectory(allocator, path) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
    const shard = try allocator.print("{s}/objects/{s}", .{ root, digest[0..2] });
    defer allocator.free(shard);
    durability.syncParentDirectory(allocator, shard) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
    const outer = try allocator.print("{s}/objects", .{root});
    defer allocator.free(outer);
    durability.syncParentDirectory(allocator, outer) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
}

test "commit validation rejects corrupt loose object and accepts intact orphan" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try a.print(".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer a.free(root);
    const digest = try put(a, std.testing.io, root, "orphan");
    try verifyForCommit(a, std.testing.io, root, &digest);
    const path = try objectPath(a, root, &digest);
    defer a.free(path);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = path, .data = "corrupt" });
    try std.testing.expectError(error.IntegrityCheckFailed, verifyForCommit(a, std.testing.io, root, &digest));
}
