const std = @import("std");
const pack = @import("pack.zig");
const Index = @import("content_index.zig").Index;
const durability = @import("durability.zig");
pub const max_pack_bytes = 16 * 1024 * 1024;

/// Single writer under the owning Engine lock. Each pack is immutable once published.
pub const Store = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    root: []const u8,
    index: Index,
    next_id: u64 = 1,
    poisoned: bool = false,

    fn path(self: *const Store, id: u64) ![]u8 {
        return std.fmt.allocPrint(self.allocator, "{s}/packs/pack-{d:0>8}.bin", .{self.root, id});
    }

    pub fn open(a: std.mem.Allocator, io: std.Io, root: []const u8) !Store {
        var self: Store = .{ .allocator = a, .io = io, .root = root, .index = Index.init(a) };
        errdefer self.index.deinit();
        const folder = try std.fmt.allocPrint(a, "{s}/packs", .{root});
        defer a.free(folder);
        try std.Io.Dir.cwd().createDirPath(io, folder);
        durability.syncParentDirectory(a, folder) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
        var dir = try std.Io.Dir.cwd().openDir(io, folder, .{ .iterate = true });
        defer dir.close(io);
        var it = dir.iterate();
        var count: u64 = 0;
        var highest: u64 = 0;
        while (try it.next(io)) |entry| {
            if (!std.mem.startsWith(u8, entry.name, "pack-") or !std.mem.endsWith(u8, entry.name, ".bin")) continue;
            if (entry.kind != .file) return error.InvalidPackInventory;
            const id = std.fmt.parseInt(u64, entry.name[5..entry.name.len-4], 10) catch return error.InvalidPackInventory;
            if (id == 0 or id > Index.max_entries) return error.InvalidPackInventory;
            const canonical = try std.fmt.allocPrint(a, "pack-{d:0>8}.bin", .{id});
            defer a.free(canonical);
            if (!std.mem.eql(u8, canonical, entry.name)) return error.InvalidPackInventory;
            count += 1;
            highest = @max(highest, id);
        }
        if (count != highest) return error.MissingPack;
        while (self.next_id <= highest) : (self.next_id += 1) {
            const p = try self.path(self.next_id);
            defer a.free(p);
            const bytes = try std.Io.Dir.cwd().readFileAlloc(io, p, a, .limited(max_pack_bytes));
            defer a.free(bytes);
            if (bytes.len == 0) return error.InvalidPackInventory;
            try self.index.scan(self.next_id, bytes);
        }
        return self;
    }

    pub fn deinit(self: *Store) void { self.index.deinit(); }

    /// Publish one immutable pack containing previously unseen chunks.
    /// Caller must reopen after any publication error before retrying.
    pub fn put(self: *Store, data: []const u8) ![32]u8 {
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(data, &digest, .{});
        if (data.len == 0 or data.len > pack.max_chunk) return error.InvalidChunkLength;
        if (self.poisoned) return error.WriterPoisoned;
        if (self.index.find(digest) != null) {
            const existing = try self.get(digest);
            defer self.allocator.free(existing);
            if (!std.mem.eql(u8, existing, data)) return error.InvalidChunkLocator;
            return digest;
        }
        if (self.next_id > Index.max_entries or self.index.entries.count() >= Index.max_entries) return error.IndexLimit;
        const bytes = try pack.encode(self.allocator, data);
        defer self.allocator.free(bytes);
        const p = try self.path(self.next_id);
        defer self.allocator.free(p);
        var atomic = try std.Io.Dir.cwd().createFileAtomic(self.io, p, .{ .replace = false });
        defer atomic.deinit(self.io);
        try self.index.entries.ensureUnusedCapacity(1);
        try atomic.file.writePositionalAll(self.io, bytes, 0);
        try atomic.file.sync(self.io);
        // Namespace publication can succeed even when the operation reports an error.
        errdefer self.poisoned = true;
        try atomic.link(self.io);
        durability.syncParentDirectory(self.allocator, p) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
        self.index.entries.putAssumeCapacity(digest, .{ .pack_id = self.next_id, .offset = 0, .length = @intCast(data.len) });
        self.next_id += 1;
        return digest;
    }

    pub fn get(self: *Store, digest: [32]u8) ![]u8 {
        const locator = self.index.find(digest) orelse return error.MissingChunk;
        const p = try self.path(locator.pack_id);
        defer self.allocator.free(p);
        const file = try std.Io.Dir.cwd().openFile(self.io, p, .{ .allow_directory = false, .follow_symlinks = false });
        defer file.close(self.io);
        const size = (try file.stat(self.io)).size;
        if (size > max_pack_bytes) return error.InvalidPackInventory;
        const bytes = try self.allocator.alloc(u8, @intCast(size));
        defer self.allocator.free(bytes);
        if (try file.readPositionalAll(self.io, bytes, 0) != bytes.len) return error.InvalidPackInventory;
        const record = try pack.decode(bytes, @intCast(locator.offset));
        if (!std.mem.eql(u8, &record.digest, &digest) or record.data.len != locator.length) return error.InvalidChunkLocator;
        return self.allocator.dupe(u8, record.data);
    }
};

test "durable chunk deduplication and index rebuild" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer a.free(root);
    var digest: [32]u8 = undefined;
    {
        var store = try Store.open(a, std.testing.io, root);
        defer store.deinit();
        digest = try store.put("same");
        try std.testing.expectEqual(digest, try store.put("same"));
        try std.testing.expectEqual(@as(usize, 1), store.index.entries.count());
    }
    var store = try Store.open(a, std.testing.io, root);
    defer store.deinit();
    const bytes = try store.get(digest);
    defer a.free(bytes);
    try std.testing.expectEqualStrings("same", bytes);
}
