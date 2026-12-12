const std = @import("std");
const pack = @import("pack.zig");
const ids = @import("../core/ids.zig");
const Index = @import("content_index.zig").Index;
const read_cache = @import("read_cache.zig");
const compression = @import("compression.zig");
const crash = @import("crash_hook.zig");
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
    active_batch: bool = false,
    read_only: bool = false,
    physical_bytes: u64 = 0,
    published_pack_bytes:u64=0,
    cache: read_cache.Cache = .{},

    pub fn path(self: *const Store, id: ids.PackId) ![]u8 {
        return std.fmt.allocPrint(self.allocator, "{s}/packs/pack-{d:0>8}.bin", .{self.root, id.number});
    }

    pub fn open(a: std.mem.Allocator, io: std.Io, root: []const u8) !Store {
        return openMode(a, io, root, false);
    }

    pub fn openReadOnly(a: std.mem.Allocator, io: std.Io, root: []const u8) !Store {
        return openMode(a, io, root, true);
    }

    fn openMode(a: std.mem.Allocator, io: std.Io, root: []const u8, read_only: bool) !Store {
        var self: Store = .{ .allocator = a, .io = io, .root = root, .index = Index.init(a), .read_only = read_only };
        errdefer self.index.deinit();
        const folder = try std.fmt.allocPrint(a, "{s}/packs", .{root});
        defer a.free(folder);
        if (!read_only) {
            try std.Io.Dir.cwd().createDirPath(io, folder);
            durability.syncParentDirectory(a, folder) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
        }
        var dir = try std.Io.Dir.cwd().openDir(io, folder, .{ .iterate = true, .follow_symlinks = false });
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
            const p = try self.path(.{ .number = self.next_id });
            defer a.free(p);
            const bytes = try self.readPack(p);
            defer a.free(bytes);
            if (bytes.len == 0) return error.InvalidPackInventory;
            try self.index.scan(self.next_id, bytes);
            self.physical_bytes += bytes.len;
        }
        return self;
    }

    pub fn deinit(self: *Store) void { self.cache.clear(self.allocator); self.index.deinit(); }

    fn openPack(self: *Store, p: []const u8) !std.Io.File {
        const slash = std.mem.lastIndexOfScalar(u8, p, '/') orelse return error.InvalidPackInventory;
        var dir = try std.Io.Dir.cwd().openDir(self.io, p[0..slash], .{ .follow_symlinks = false });
        defer dir.close(self.io);
        return dir.openFile(self.io, p[slash+1..], .{ .allow_directory = false, .follow_symlinks = false });
    }

    pub fn readPack(self: *Store, p: []const u8) ![]u8 {
        const file = try self.openPack(p);
        defer file.close(self.io);
        const size = (try file.stat(self.io)).size;
        if (size == 0 or size > max_pack_bytes) return error.InvalidPackInventory;
        const bytes = try self.allocator.alloc(u8, @intCast(size));
        errdefer self.allocator.free(bytes);
        if (try file.readPositionalAll(self.io, bytes, 0) != bytes.len or (try file.stat(self.io)).size != size) return error.InvalidPackInventory;
        return bytes;
    }

    pub const Batch = struct {
        store: *Store,
        allocator: std.mem.Allocator,
        bytes: std.ArrayList(u8) = .empty,
        pending: Index,
        policy: ?compression.Policy,
        closed: bool = false,

        pub fn cancel(self: *Batch) void {
            if (!self.closed) self.store.active_batch = false;
            self.closed = true;
        }
        pub fn deinit(self: *Batch) void {
            self.cancel();
            self.bytes.deinit(self.allocator);
            self.pending.deinit();
        }
        pub fn put(self: *Batch, data: []const u8) ![32]u8 {
            if (self.closed or self.store.poisoned) return error.WriterPoisoned;
            errdefer self.cancel();
            if (data.len == 0 or data.len > pack.max_chunk) return error.InvalidChunkLength;
            var digest: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(data, &digest, .{});
            if (self.pending.find(digest)) |loc| {
                const existing = try pack.decodeOwned(self.store.allocator, self.bytes.items, @intCast(loc.offset));
                defer self.store.allocator.free(existing);
                if (!std.mem.eql(u8, existing, data)) return error.InvalidChunkLocator;
                return digest;
            }
            if (self.store.index.find(digest) != null) {
                const existing = try self.store.get(digest);
                defer self.store.allocator.free(existing);
                if (!std.mem.eql(u8, existing, data)) return error.InvalidChunkLocator;
                return digest;
            }
            if (self.store.index.entries.count() + self.pending.entries.count() >= Index.max_entries) return error.IndexLimit;
            const encoded = try pack.encodeWithPolicy(self.store.allocator, data, self.policy);
            defer self.store.allocator.free(encoded);
            const prefix = if (self.bytes.items.len == 0) pack.seal_header.len else self.bytes.items.len;
            if (prefix + encoded.len + pack.seal_size > max_pack_bytes) try self.flush();
            if (pack.seal_header.len + encoded.len + pack.seal_size > max_pack_bytes) return error.InvalidChunkLength;
            if (self.bytes.items.len == 0) try self.bytes.appendSlice(self.store.allocator, pack.seal_header);
            const offset = self.bytes.items.len;
            const header = try pack.parseHeader(encoded);
            try self.bytes.appendSlice(self.store.allocator, encoded);
            try self.pending.add(digest, .{ .pack_id = self.store.next_id, .offset = offset, .length = header.logical, .stored_length = header.stored, .codec = header.codec });
            return digest;
        }
        fn flush(self: *Batch) !void {
            if (self.pending.entries.count() == 0) return;
            const store = self.store;
            if (store.next_id > Index.max_entries) return error.IndexLimit;
            const pack_path = try store.path(.{ .number = store.next_id });
            defer store.allocator.free(pack_path);
            try store.index.entries.ensureUnusedCapacity(@intCast(self.pending.entries.count()));
            const footer = pack.seal(self.bytes.items);
            var atomic = try std.Io.Dir.cwd().createFileAtomic(store.io, pack_path, .{ .replace = false });
            defer atomic.deinit(store.io);
            try atomic.file.writePositionalAll(store.io, self.bytes.items, 0);
            try atomic.file.writePositionalAll(store.io, &footer, self.bytes.items.len);
            try atomic.file.sync(store.io);
            crash.hit("pack_file_synced");
            errdefer store.poisoned = true;
            try atomic.link(store.io);
            crash.hit("pack_linked");
            durability.syncParentDirectory(store.allocator, pack_path) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
            crash.hit("pack_directory_synced");
            durability.syncDirectory(store.allocator, store.root) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
            crash.hit("pack_root_synced");
            var it = self.pending.entries.iterator();
            while (it.next()) |entry| {
                store.index.entries.putAssumeCapacity(entry.key_ptr.*, entry.value_ptr.*);
                store.index.physical_records += 1;
                store.index.physical_stored_bytes += entry.value_ptr.stored_length;
            }
            store.physical_bytes += self.bytes.items.len + footer.len;
            store.published_pack_bytes +|= self.bytes.items.len + footer.len;
            store.next_id += 1;
            self.pending.entries.clearRetainingCapacity();
            self.bytes.clearRetainingCapacity();
        }
        pub fn finish(self: *Batch) !void {
            if (self.closed or self.store.poisoned) return error.WriterPoisoned;
            defer self.cancel();
            try self.flush();
        }
    };

    pub fn beginBatch(self: *Store, policy: ?compression.Policy) !Batch {
        if (self.read_only) return error.ReadOnly;
        if (self.poisoned) return error.WriterPoisoned;
        if (self.active_batch) return error.WriterBusy;
        self.active_batch = true;
        return .{ .store = self, .allocator = self.allocator, .pending = Index.init(self.allocator), .policy = policy };
    }

    pub fn put(self: *Store, data: []const u8) ![32]u8 {
        var batch = try self.beginBatch(null);
        defer batch.deinit();
        const id = try batch.put(data);
        try batch.finish();
        return id;
    }

    pub fn setCacheBudget(self: *Store, bytes: usize) void {
        self.cache.setBudget(self.allocator, if (self.read_only) bytes else 0);
    }

    pub fn getCached(self: *Store, digest: [32]u8) ![]u8 {
        if (!self.read_only or self.cache.budget == 0) return self.get(digest);
        if (try self.cache.get(self.allocator, digest)) |bytes| return bytes;
        const bytes = try self.get(digest);
        self.cache.remember(self.allocator, digest, bytes);
        return bytes;
    }

    /// Direct disk authentication; never read the cache for verify or writes.
    pub fn get(self: *Store, digest: [32]u8) ![]u8 {
        const locator = self.index.findChunk(.{ .sha256 = digest }) orelse return error.MissingChunk;
        const p = try self.path(locator.packId());
        defer self.allocator.free(p);
        const file = try self.openPack(p);
        defer file.close(self.io);
        const size = (try file.stat(self.io)).size;
        const header_size: usize = if (locator.codec == .raw) pack.header_size else pack.compressed_header_size;
        const record_size = header_size + @as(usize, locator.stored_length);
        if (size > max_pack_bytes or locator.offset > size or record_size > size - locator.offset) return error.InvalidChunkLocator;
        const bytes = try self.allocator.alloc(u8, record_size);
        defer self.allocator.free(bytes);
        if (try file.readPositionalAll(self.io, bytes, locator.offset) != bytes.len) return error.InvalidChunkLocator;
        const header = try pack.parseHeader(bytes);
        if (!std.mem.eql(u8, &header.digest, &digest) or header.logical != locator.length or header.stored != locator.stored_length or header.codec != locator.codec) return error.InvalidChunkLocator;
        return pack.decodeOwned(self.allocator, bytes, 0);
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

test "multi record sealed pack rebuild and positional reads" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer a.free(root);
    var first: [32]u8 = undefined;
    var second: [32]u8 = undefined;
    {
        var store = try Store.open(a, std.testing.io, root);
        defer store.deinit();
        var batch = try store.beginBatch(null);
        defer batch.deinit();
        first = try batch.put("first");
        second = try batch.put("second");
        try std.testing.expectEqual(first, try batch.put("first"));
        try batch.finish();
        try std.testing.expectEqual(@as(u64, 2), store.next_id);
    }
    var store = try Store.openReadOnly(a, std.testing.io, root);
    defer store.deinit();
    try std.testing.expectEqual(store.index.find(first).?.pack_id, store.index.find(second).?.pack_id);
    const bytes = try store.get(second);
    defer a.free(bytes);
    try std.testing.expectEqualStrings("second", bytes);
}

test "pack rollover respects byte limit and rebuilds all locators" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try a.print(".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer a.free(root);
    const data = try a.alloc(u8, pack.max_chunk);
    defer a.free(data);
    @memset(data, 0);
    var digests: [4][32]u8 = undefined;
    {
        var store = try Store.open(a, std.testing.io, root);
        defer store.deinit();
        var batch = try store.beginBatch(null);
        defer batch.deinit();
        for (&digests, 0..) |*digest, n| {
            data[0] = @intCast(n);
            digest.* = try batch.put(data);
        }
        try batch.finish();
        try std.testing.expectEqual(@as(u64, 3), store.next_id);
    }
    var store = try Store.openReadOnly(a, std.testing.io, root);
    defer store.deinit();
    try std.testing.expectEqual(@as(usize, 4), store.index.entries.count());
    for (digests, 0..) |digest, n| {
        const bytes = try store.get(digest);
        defer a.free(bytes);
        try std.testing.expectEqual(@as(u8, @intCast(n)), bytes[0]);
    }
    try std.testing.expectError(error.ReadOnly, store.beginBatch(null));
}

test "published pack loss and truncation fail index rebuild" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try a.print(".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer a.free(root);
    {
        var store = try Store.open(a, std.testing.io, root);
        defer store.deinit();
        _ = try store.put("one");
        _ = try store.put("two");
    }
    const first = try a.print("{s}/packs/pack-00000001.bin", .{root});
    defer a.free(first);
    const bytes = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, first, a, .limited(max_pack_bytes));
    defer a.free(bytes);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = first, .data = bytes[0..bytes.len-1] });
    try std.testing.expectError(error.InvalidPackSeal, Store.openReadOnly(a, std.testing.io, root));
    try std.Io.Dir.cwd().deleteFile(std.testing.io, first);
    try std.testing.expectError(error.MissingPack, Store.openReadOnly(a, std.testing.io, root));
}

test "mixed raw and compressed records rebuild and decode" {
    if (comptime !@import("build_options").zstd) return error.SkipZigTest;
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try a.print(".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer a.free(root);
    const data: [8192]u8 = @splat(42);
    var raw: [32]u8 = undefined;
    var compressed: [32]u8 = undefined;
    {
        var store = try Store.open(a, std.testing.io, root);
        defer store.deinit();
        var batch = try store.beginBatch(.{});
        defer batch.deinit();
        raw = try batch.put("small raw");
        compressed = try batch.put(&data);
        try batch.finish();
    }
    var store = try Store.openReadOnly(a, std.testing.io, root);
    defer store.deinit();
    try std.testing.expectEqual(pack.Codec.raw, store.index.find(raw).?.codec);
    try std.testing.expectEqual(pack.Codec.zstd, store.index.find(compressed).?.codec);
    const decoded = try store.get(compressed);
    defer a.free(decoded);
    try std.testing.expectEqualSlices(u8, &data, decoded);
}
