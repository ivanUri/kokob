const std = @import("std");
const chunker = @import("chunker.zig");
const manifest_mod = @import("blob_manifest.zig");
const ChunkStore = @import("chunk_store.zig").Store;
const durability = @import("durability.zig");

pub const Store = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    root: []const u8,
    chunks: ChunkStore,

    pub fn open(a: std.mem.Allocator, io: std.Io, root: []const u8) !Store {
        var chunks = try ChunkStore.open(a, io, root);
        errdefer chunks.deinit();
        const dir = try std.fmt.allocPrint(a, "{s}/manifests", .{root});
        defer a.free(dir);
        try std.Io.Dir.cwd().createDirPath(io, dir);
        durability.syncParentDirectory(a, dir) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
        return .{ .allocator = a, .io = io, .root = root, .chunks = chunks };
    }

    pub fn deinit(self: *Store) void { self.chunks.deinit(); }

    fn manifestPath(self: *const Store, digest: [32]u8) ![]u8 {
        const hex = std.fmt.bytesToHex(digest, .lower);
        return std.fmt.allocPrint(self.allocator, "{s}/manifests/{s}.kobm", .{ self.root, &hex });
    }

    pub fn put(self: *Store, data: []const u8, config: chunker.Config) ![32]u8 {
        if (data.len > manifest_mod.max_blob_bytes) return error.ManifestLimit;
        var cutter = try chunker.Chunker.init(config);
        var entries: std.ArrayList(manifest_mod.Entry) = .empty;
        defer entries.deinit(self.allocator);
        var start: usize = 0;
        for (data, 0..) |byte, i| {
            if (cutter.push(byte)) |length| {
                const piece = data[start..][0..length];
                const id = try self.chunks.put(piece);
                try entries.append(self.allocator, .{ .digest = id, .length = length });
                start += length;
                _ = i;
            }
        }
        if (cutter.finish()) |length| {
            const id = try self.chunks.put(data[start..][0..length]);
            try entries.append(self.allocator, .{ .digest = id, .length = length });
        }
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(data, &digest, .{});
        const manifest: manifest_mod.Manifest = .{ .digest = digest, .size = data.len, .algorithm = config.algorithm, .entries = entries.items };
        const encoded = try manifest.encode(self.allocator);
        defer self.allocator.free(encoded);
        const path = try self.manifestPath(digest);
        defer self.allocator.free(path);
        var atomic = try std.Io.Dir.cwd().createFileAtomic(self.io, path, .{ .replace = false, .make_path = true });
        defer atomic.deinit(self.io);
        try atomic.file.writePositionalAll(self.io, encoded, 0);
        try atomic.file.sync(self.io);
        atomic.link(self.io) catch |err| switch (err) {
            error.PathAlreadyExists => {
                const old = try std.Io.Dir.cwd().readFileAlloc(self.io, path, self.allocator, .limited(4 * 1024 * 1024));
                defer self.allocator.free(old);
                if (!std.mem.eql(u8, old, encoded)) return error.ManifestCollision;
            },
            else => return err,
        };
        durability.syncParentDirectory(self.allocator, path) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
        return digest;
    }

    pub fn get(self: *Store, digest: [32]u8) ![]u8 {
        const path = try self.manifestPath(digest);
        defer self.allocator.free(path);
        const encoded = try std.Io.Dir.cwd().readFileAlloc(self.io, path, self.allocator, .limited(4 * 1024 * 1024));
        defer self.allocator.free(encoded);
        const manifest = try manifest_mod.Manifest.decode(self.allocator, encoded);
        defer self.allocator.free(manifest.entries);
        if (!std.mem.eql(u8, &manifest.digest, &digest)) return error.ManifestIdentityMismatch;
        const output = try self.allocator.alloc(u8, @intCast(manifest.size));
        errdefer self.allocator.free(output);
        var offset: usize = 0;
        for (manifest.entries) |entry| {
            const bytes = try self.chunks.get(entry.digest);
            defer self.allocator.free(bytes);
            if (bytes.len != entry.length or offset > output.len or bytes.len > output.len - offset) return error.InvalidManifest;
            @memcpy(output[offset..][0..bytes.len], bytes);
            offset += bytes.len;
        }
        if (offset != output.len) return error.InvalidManifest;
        var actual: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(output, &actual, .{});
        if (!std.mem.eql(u8, &actual, &digest)) return error.ContentIntegrityFailed;
        return output;
    }
};

test "chunked content roundtrip and cross-blob chunk deduplication" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer a.free(root);
    var store = try Store.open(a, std.testing.io, root);
    defer store.deinit();
    const config: chunker.Config = .{ .algorithm = .fixed_v1, .min = 4, .avg = 4, .max = 8 };
    const one = try store.put("abcdefgh", config);
    const two = try store.put("abcdWXYZ", config);
    const before = store.chunks.index.entries.count();
    try std.testing.expectEqual(one, one);
    try std.testing.expectEqual(@as(usize, 3), before);
    const restored = try store.get(one);
    defer a.free(restored);
    try std.testing.expectEqualStrings("abcdefgh", restored);
    const restored_two = try store.get(two);
    defer a.free(restored_two);
    try std.testing.expectEqualStrings("abcdWXYZ", restored_two);
}
