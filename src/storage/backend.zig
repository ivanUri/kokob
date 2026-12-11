const std = @import("std");
const durability = @import("durability.zig");
const crash_hook = @import("crash_hook.zig");

fn segmentNumber(name: []const u8) !?u64 {
    if (!std.mem.startsWith(u8, name, "segment-") or !std.mem.endsWith(u8, name, ".log")) return null;
    const digits = name[8..name.len - 4];
    if (digits.len < 8 or (digits.len > 8 and digits[0] == '0')) return error.InvalidSegmentName;
    for (digits) |c| if (c < '0' or c > '9') return error.InvalidSegmentName;
    const n = std.fmt.parseInt(u64, digits, 10) catch return error.InvalidSegmentName;
    if (n == 0) return error.InvalidSegmentName;
    return n;
}

/// Minimal storage contract used by the log engine. Implementations must make
/// writeAt append-safe, sync durable, and truncate persistent before returning.
pub const FileSystem = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    lock_file: ?std.Io.File = null,

    pub fn acquireLock(self: *FileSystem, root: []const u8) !void {
        return self.acquireLockMode(root, .exclusive, false);
    }
    pub fn acquireReadLock(self: *FileSystem, root: []const u8) !void {
        return self.acquireLockMode(root, .shared, false);
    }
    pub fn tryAcquireLock(self: *FileSystem, root: []const u8) !void {
        return self.acquireLockMode(root, .exclusive, true);
    }
    fn acquireLockMode(self: *FileSystem, root: []const u8, mode: std.Io.File.Lock, nonblocking: bool) !void {
        const path = try self.allocator.print("{s}/state/writer.lock", .{root});
        defer self.allocator.free(path);
        self.lock_file = std.Io.Dir.cwd().openFile(self.io, path, .{
            .mode = .read_write,
            .lock = mode,
            .lock_nonblocking = nonblocking,
        }) catch |err| switch (err) {
            error.FileNotFound => blk: {
                if (mode == .shared) return error.StoreNotInitialized;
                break :blk try std.Io.Dir.cwd().createFile(self.io, path, .{
                    .read = true,
                    .lock = mode,
                    .lock_nonblocking = nonblocking,
                });
            },
            else => return err,
        };
        if (mode == .exclusive) self.syncParentDirectory(path) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
    }
    pub fn releaseLock(self: *FileSystem) void {
        if (self.lock_file) |file| file.close(self.io);
        self.lock_file = null;
    }
    pub fn segmentCount(self: *FileSystem, root: []const u8) !u64 {
        const path = try self.allocator.print("{s}/segments", .{root});
        defer self.allocator.free(path);
        var dir = try std.Io.Dir.cwd().openDir(self.io, path, .{ .iterate = true });
        defer dir.close(self.io);
        var it = dir.iterate();
        var count: u64 = 0;
        var highest: u64 = 0;
        while (try it.next(self.io)) |entry| {
            const n = (try segmentNumber(entry.name)) orelse continue;
            if (entry.kind != .file) return error.InvalidSegmentName;
            count += 1;
            highest = @max(highest, n);
        }
        if (count != highest) return error.SegmentSequenceGap;
        return count;
    }
    pub fn readAll(self: *FileSystem, path: []const u8) !?[]u8 {
        return std.Io.Dir.cwd().readFileAlloc(self.io, path, self.allocator, .limited(64 * 1024 * 1024)) catch |err| switch (err) {
            error.FileNotFound => null,
            else => return err,
        };
    }
    pub fn create(self: *FileSystem, path: []const u8) !void {
        const file = try std.Io.Dir.cwd().createFile(self.io, path, .{ .exclusive = true, .read = true, .lock = .exclusive });
        file.close(self.io);
        const is_segment = std.mem.indexOf(u8, path, "/segments/segment-") != null;
        if (is_segment) crash_hook.hit("segment-file-created");
        self.syncParentDirectory(path) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
        if (is_segment) crash_hook.hit("segment-directory-synced");
    }
    pub fn writeAt(self: *FileSystem, path: []const u8, offset: u64, bytes: []const u8) !void {
        const file = try std.Io.Dir.cwd().openFile(self.io, path, .{ .mode = .read_write, .lock = .exclusive });
        defer file.close(self.io);
        try file.writePositionalAll(self.io, bytes, offset);
    }
    pub fn truncate(self: *FileSystem, path: []const u8, length: u64) !void {
        const file = try std.Io.Dir.cwd().openFile(self.io, path, .{ .mode = .read_write, .lock = .exclusive });
        defer file.close(self.io);
        try file.setLength(self.io, length);
        try file.sync(self.io);
    }
    pub fn atomicWrite(self: *FileSystem, path: []const u8, bytes: []const u8) !void {
        const is_image = std.mem.indexOf(u8, path, "catalog-") != null;
        var atomic = try std.Io.Dir.cwd().createFileAtomic(self.io, path, .{ .replace = true });
        defer atomic.deinit(self.io);
        try atomic.file.writePositionalAll(self.io, bytes, 0);
        if (is_image) crash_hook.hit("image-temp-written") else crash_hook.hit("checkpoint-temp-written");
        try atomic.file.sync(self.io);
        if (is_image) crash_hook.hit("image-temp-synced") else crash_hook.hit("checkpoint-temp-synced");
        try atomic.replace(self.io);
        if (is_image) crash_hook.hit("image-renamed") else crash_hook.hit("checkpoint-renamed");
        self.syncParentDirectory(path) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
        if (is_image) crash_hook.hit("image-directory-synced") else crash_hook.hit("checkpoint-directory-synced");
    }
    pub fn syncDirectory(self: *FileSystem, path: []const u8) !void {
        try durability.syncDirectory(self.allocator, path);
    }
    pub fn syncParentDirectory(self: *FileSystem, path: []const u8) !void {
        try durability.syncParentDirectory(self.allocator, path);
    }
    pub fn sync(self: *FileSystem, path: []const u8) !void {
        const file = try std.Io.Dir.cwd().openFile(self.io, path, .{ .mode = .read_write, .lock = .exclusive });
        defer file.close(self.io);
        try file.sync(self.io);
    }
};

/// Deterministic in-memory backend used by the real LogStore implementation in tests.
pub const MemoryFault = struct {
    allocator: std.mem.Allocator,
    files: std.StringHashMap(std.ArrayList(u8)),
    fail_after_bytes: ?usize = null,
    max_write_size: usize = std.math.maxInt(usize),
    fail_sync: bool = false,
    fail_rename: bool = false,
    fail_truncate: bool = false,
    fail_directory_sync: bool = false,
    directory_sync_fail_after: ?usize = null,
    directory_sync_count: usize = 0,
    written: usize = 0,
    fault_seed: u64 = 0,
    durable: std.StringHashMap([]u8),

    pub fn init(allocator: std.mem.Allocator) MemoryFault {
        return .{
            .allocator = allocator,
            .files = std.StringHashMap(std.ArrayList(u8)).init(allocator),
            .durable = std.StringHashMap([]u8).init(allocator),
        };
    }
    /// Select a deterministic byte offset from a reproducible seed.
    pub fn setSeededWriteFailure(self: *MemoryFault, seed: u64, max_offset: usize) void {
        var z = seed +% 0x9e3779b97f4a7c15;
        z = (z ^ (z >> 30)) *% 0xbf58476d1ce4e5b9;
        z = (z ^ (z >> 27)) *% 0x94d049bb133111eb;
        z ^= z >> 31;
        self.fault_seed = seed;
        self.fail_after_bytes = self.written + (if (max_offset == 0) 0 else @as(usize, @intCast(z % max_offset)));
    }
    pub fn clearFaults(self: *MemoryFault) void {
        self.fail_after_bytes = null;
        self.fail_sync = false;
        self.fail_rename = false;
        self.fail_truncate = false;
        self.fail_directory_sync = false;
        self.directory_sync_fail_after = null;
        self.max_write_size = std.math.maxInt(usize);
    }
    pub fn deinit(self: *MemoryFault) void {
        var it = self.files.iterator();
        while (it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            entry.value_ptr.deinit(self.allocator);
        }
        self.files.deinit();
        var dit = self.durable.iterator();
        while (dit.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.*);
        }
        self.durable.deinit();
    }
    fn get(self: *MemoryFault, path: []const u8) !*std.ArrayList(u8) {
        const entry = try self.files.getOrPut(path);
        if (!entry.found_existing) {
            entry.key_ptr.* = try self.allocator.dupe(u8, path);
            entry.value_ptr.* = .empty;
        }
        return entry.value_ptr;
    }
    pub fn acquireLock(_: *MemoryFault, _: []const u8) !void {}
    pub fn acquireReadLock(_: *MemoryFault, _: []const u8) !void {}
    pub fn tryAcquireLock(_: *MemoryFault, _: []const u8) !void {}
    pub fn releaseLock(_: *MemoryFault) void {}
    pub fn syncDirectory(self: *MemoryFault, _: []const u8) !void {
        if (self.fail_directory_sync) return error.InjectedDirectorySyncFailure;
        if (self.directory_sync_fail_after) |limit| {
            if (self.directory_sync_count >= limit) return error.InjectedDirectorySyncFailure;
        }
        self.directory_sync_count += 1;
    }
    pub fn syncParentDirectory(self: *MemoryFault, path: []const u8) !void {
        const index = std.mem.lastIndexOfScalar(u8, path, '/') orelse return self.syncDirectory(".");
        const parent = if (index == 0) path[0..1] else path[0..index];
        return self.syncDirectory(parent);
    }
    pub fn segmentCount(self: *MemoryFault, root: []const u8) !u64 {
        const prefix = try self.allocator.print("{s}/segments/", .{root});
        defer self.allocator.free(prefix);
        var it = self.files.keyIterator();
        var count: u64 = 0;
        var highest: u64 = 0;
        while (it.next()) |path| {
            if (!std.mem.startsWith(u8, path.*, prefix)) continue;
            const n = (try segmentNumber(path.*[prefix.len..])) orelse continue;
            count += 1;
            highest = @max(highest, n);
        }
        if (count != highest) return error.SegmentSequenceGap;
        return count;
    }
    pub fn readAll(self: *MemoryFault, path: []const u8) !?[]u8 {
        const entry = self.files.get(path) orelse return null;
        return try self.allocator.dupe(u8, entry.items);
    }
    pub fn create(self: *MemoryFault, path: []const u8) !void {
        if (self.files.contains(path)) return error.PathAlreadyExists;
        _ = try self.get(path);
        try self.syncParentDirectory(path);
        try self.sync(path);
    }
    pub fn writeAt(self: *MemoryFault, path: []const u8, offset: u64, bytes: []const u8) !void {
        const target = try self.get(path);
        const start: usize = @intCast(offset);
        if (target.items.len != start) return error.InvalidWriteOffset;
        var pos: usize = 0;
        while (pos < bytes.len) {
            if (self.fail_after_bytes) |limit| {
                if (self.written >= limit) return error.InjectedWriteFailure;
            }
            const amount = if (self.fail_after_bytes) |limit|
                @min(bytes.len - pos, @min(self.max_write_size, limit - self.written))
            else
                @min(bytes.len - pos, self.max_write_size);
            if (amount == 0) return error.InjectedWriteFailure;
            try target.appendSlice(self.allocator, bytes[pos .. pos + amount]);
            pos += amount;
            self.written += amount;
        }
    }
    pub fn truncate(self: *MemoryFault, path: []const u8, length: u64) !void {
        if (self.fail_truncate) return error.InjectedTruncateFailure;
        const target = self.files.getPtr(path) orelse return error.FileNotFound;
        const n: usize = @intCast(length);
        if (n > target.items.len) return error.InvalidTruncate;
        target.shrinkRetainingCapacity(n);
        try self.sync(path);
    }
    pub fn atomicWrite(self: *MemoryFault, path: []const u8, bytes: []const u8) !void {
        const temp = try self.allocator.print("{s}.atomic-tmp", .{path});
        defer self.allocator.free(temp);
        try self.create(temp);
        try self.writeAt(temp, 0, bytes);
        try self.sync(temp);
        if (self.fail_rename) return error.InjectedRenameFailure;
        const replacement = try self.allocator.dupe(u8, bytes);
        if (self.files.fetchRemove(path)) |old| {
            self.allocator.free(old.key);
            var old_list = old.value;
            old_list.deinit(self.allocator);
        }
        var list: std.ArrayList(u8) = .empty;
        try list.appendSlice(self.allocator, replacement);
        self.allocator.free(replacement);
        try self.files.put(try self.allocator.dupe(u8, path), list);
        // The new name is not durable until the parent directory sync succeeds.
        try self.syncParentDirectory(path);
        const durable_copy = try self.allocator.dupe(u8, bytes);
        if (self.durable.fetchRemove(path)) |old| {
            self.allocator.free(old.key);
            self.allocator.free(old.value);
        }
        try self.durable.put(try self.allocator.dupe(u8, path), durable_copy);
        if (self.files.fetchRemove(temp)) |old| { self.allocator.free(old.key); var old_list = old.value; old_list.deinit(self.allocator); }
        if (self.durable.fetchRemove(temp)) |old| { self.allocator.free(old.key); self.allocator.free(old.value); }
    }
    pub fn sync(self: *MemoryFault, path: []const u8) !void {
        if (self.fail_sync) return error.InjectedSyncFailure;
        const target = self.files.get(path) orelse return error.FileNotFound;
        const copy = try self.allocator.dupe(u8, target.items);
        if (self.durable.fetchRemove(path)) |old| {
            self.allocator.free(old.key);
            self.allocator.free(old.value);
        }
        try self.durable.put(try self.allocator.dupe(u8, path), copy);
    }
    /// Explicit namespace-loss fault, independent of file-byte corruption.
    pub fn loseDirectoryEntry(self: *MemoryFault, path: []const u8) !void {
        const durable = self.durable.fetchRemove(path) orelse return error.FileNotFound;
        self.allocator.free(durable.key);
        self.allocator.free(durable.value);
        if (self.files.fetchRemove(path)) |live| {
            self.allocator.free(live.key);
            var list = live.value;
            list.deinit(self.allocator);
        }
    }

    pub fn flipDurableByte(self: *MemoryFault, path: []const u8, offset: usize, mask: u8) !void {
        const durable_bytes = self.durable.getPtr(path) orelse return error.FileNotFound;
        if (offset >= durable_bytes.len) return error.OffsetOutOfBounds;
        durable_bytes.*[offset] ^= mask;
        const live = self.files.getPtr(path) orelse return error.FileNotFound;
        if (offset >= live.items.len) return error.OffsetOutOfBounds;
        live.items[offset] ^= mask;
    }
    pub fn swapDurableRanges(self: *MemoryFault, path: []const u8, first: usize, second: usize, length: usize) !void {
        const durable_bytes = self.durable.getPtr(path) orelse return error.FileNotFound;
        if (first > durable_bytes.len or second > durable_bytes.len or length > durable_bytes.len - first or length > durable_bytes.len - second) return error.OffsetOutOfBounds;
        for (0..length) |i| std.mem.swap(u8, &durable_bytes.*[first + i], &durable_bytes.*[second + i]);
        const live = self.files.getPtr(path) orelse return error.FileNotFound;
        if (live.items.len != durable_bytes.len) return error.DurableLengthMismatch;
        @memcpy(live.items, durable_bytes.*);
    }

    /// Simulates power loss by restoring every file from its last successful sync.
    pub fn crash(self: *MemoryFault) !void {
        var it = self.files.iterator();
        while (it.next()) |entry| {
            entry.value_ptr.deinit(self.allocator);
            self.allocator.free(entry.key_ptr.*);
        }
        self.files.clearRetainingCapacity();
        var dit = self.durable.iterator();
        while (dit.next()) |entry| {
            const copy = try self.allocator.dupe(u8, entry.value_ptr.*);
            var list: std.ArrayList(u8) = .empty;
            try list.appendSlice(self.allocator, copy);
            try self.files.put(try self.allocator.dupe(u8, entry.key_ptr.*), list);
            self.allocator.free(copy);
        }
        self.written = 0;
    }
};


test "seeded write faults are reproducible" {
    const a = std.testing.allocator;
    var first = MemoryFault.init(a);
    defer first.deinit();
    var second = MemoryFault.init(a);
    defer second.deinit();
    first.setSeededWriteFailure(0x12345678, 1000);
    second.setSeededWriteFailure(0x12345678, 1000);
    try std.testing.expectEqual(first.fail_after_bytes.?, second.fail_after_bytes.?);
    first.clearFaults();
    try std.testing.expect(first.fail_after_bytes == null);
}

test "atomic backend publication survives simulated crash" {
    const a = std.testing.allocator;
    var backend = MemoryFault.init(a);
    defer backend.deinit();
    try backend.atomicWrite("state/catalog.bin", "complete-image");
    try backend.crash();
    const bytes = (try backend.readAll("state/catalog.bin")).?;
    defer a.free(bytes);
    try std.testing.expectEqualStrings("complete-image", bytes);
}


test "store lock allows multiple readers and excludes a writer" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/store", .{tmp.sub_path});
    defer a.free(root);
    const state = try a.print("{s}/state", .{root});
    defer a.free(state);
    try std.Io.Dir.cwd().createDirPath(std.testing.io, state);
    const lock_path = try a.print("{s}/writer.lock", .{state});
    defer a.free(lock_path);
    const initial = try std.Io.Dir.cwd().createFile(std.testing.io, lock_path, .{ .read = true });
    initial.close(std.testing.io);

    var reader_a = FileSystem{ .allocator = a, .io = std.testing.io };
    defer reader_a.releaseLock();
    try reader_a.acquireReadLock(root);
    var reader_b = FileSystem{ .allocator = a, .io = std.testing.io };
    defer reader_b.releaseLock();
    try reader_b.acquireReadLock(root);

    var writer = FileSystem{ .allocator = a, .io = std.testing.io };
    defer writer.releaseLock();
    try std.testing.expectError(error.WouldBlock, writer.tryAcquireLock(root));

    reader_a.releaseLock();
    reader_b.releaseLock();
    try writer.tryAcquireLock(root);
}


test "durable bit flips are detected during segment recovery" {
    const a = std.testing.allocator;
    const TestLog = @import("log_store.zig").LogStore(*MemoryFault, @import("log_store.zig").segment_limit);
    for (0..32) |seed| {
        var backend = MemoryFault.init(a);
        defer backend.deinit();
        {
            var log = try TestLog.init(a, &backend, "bitflip-store");
            try log.beginReserved(@splat(0x61), "payload-to-protect".len);
            try log.operation("payload-to-protect");
            try log.commit();
            log.deinit();
        }
        try backend.crash();
        const path = "bitflip-store/segments/segment-00000001.log";
        const bytes = (try backend.readAll(path)).?;
        const offset = 64 + (seed % (bytes.len - 64));
        a.free(bytes);
        try backend.flipDurableByte(path, offset, 0x01);
        try std.testing.expectError(error.CorruptSegment, TestLog.init(a, &backend, "bitflip-store"));
    }
}

test "reordered durable record ranges are rejected by the hash chain" {
    const a = std.testing.allocator;
    const TestLog = @import("log_store.zig").LogStore(*MemoryFault, @import("log_store.zig").segment_limit);
    var backend = MemoryFault.init(a);
    defer backend.deinit();
    {
        var log = try TestLog.init(a, &backend, "reorder-store");
        try log.beginReserved(@splat(0x62), "reorder-me".len);
        try log.operation("reorder-me");
        try log.commit();
        log.deinit();
    }
    try backend.crash();
    const path = "reorder-store/segments/segment-00000001.log";
    const operation_frame_len = 64 + 16 + "reorder-me".len;
    try backend.swapDurableRanges(path, 0, 80, 80);
    _ = operation_frame_len;
    try std.testing.expectError(error.CorruptSegment, TestLog.init(a, &backend, "reorder-store"));
}


test "truncated committed tail is discarded and never replayed" {
    const a = std.testing.allocator;
    const log_mod = @import("log_store.zig");
    const TestLog = log_mod.LogStore(*MemoryFault, log_mod.segment_limit);
    var backend = MemoryFault.init(a);
    defer backend.deinit();
    {
        var log = try TestLog.init(a, &backend, "truncate-store");
        try log.beginReserved(@splat(0x63), "truncate-commit".len);
        try log.operation("truncate-commit");
        try log.commit();
        log.deinit();
    }
    try backend.crash();
    const path = "truncate-store/segments/segment-00000001.log";
    const format = @import("../core/format.zig");
    const begin_len = format.header_size + 16;
    const operation_len = format.header_size + 16 + "truncate-commit".len;
    try backend.truncate(path, begin_len + operation_len);
    try backend.crash();
    var reopened = try TestLog.init(a, &backend, "truncate-store");
    const Context = struct {
        count: usize = 0,
        pub fn apply(self: *@This(), _: [16]u8, _: []const u8) !void { self.count += 1; }
    };
    var context: Context = .{};
    const summary = try reopened.replay(&context, Context.apply);
    try std.testing.expectEqual(@as(u64, 0), summary.committed_transactions);
    try std.testing.expectEqual(@as(usize, 0), context.count);
    reopened.deinit();
}


test "directory sync fault prevents atomic publication from replacing durable image" {
    const a = std.testing.allocator;
    var backend = MemoryFault.init(a);
    defer backend.deinit();
    try backend.atomicWrite("state/catalog.bin", "old-image");
    try backend.crash();

    backend.directory_sync_fail_after = backend.directory_sync_count + 1;
    try std.testing.expectError(error.InjectedDirectorySyncFailure, backend.atomicWrite("state/catalog.bin", "new-image"));
    try backend.crash();
    backend.clearFaults();

    const restored = (try backend.readAll("state/catalog.bin")).?;
    defer a.free(restored);
    try std.testing.expectEqualStrings("old-image", restored);
}

test "rename and truncate failures preserve durable target" {
    const a = std.testing.allocator;
    var backend = MemoryFault.init(a);
    defer backend.deinit();
    try backend.atomicWrite("state/image", "old");
    backend.fail_rename = true;
    try std.testing.expectError(error.InjectedRenameFailure, backend.atomicWrite("state/image", "new"));
    backend.clearFaults();
    backend.fail_truncate = true;
    try std.testing.expectError(error.InjectedTruncateFailure, backend.truncate("state/image", 1));
    try backend.crash();
    const bytes = (try backend.readAll("state/image")).?;
    defer a.free(bytes);
    try std.testing.expectEqualStrings("old", bytes);
    try backend.loseDirectoryEntry("state/image");
    try backend.crash();
    try std.testing.expect((try backend.readAll("state/image")) == null);
}
