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
pub const IoCounters=struct{
    read_calls:u64=0,read_bytes:u64=0,write_calls:u64=0,wal_write_bytes:u64=0,
    file_sync_calls:u64=0,directory_sync_calls:u64=0,derived_write_bytes:u64=0,
    atomic_writes:u64=0,truncate_calls:u64=0,
};
pub const FileSystem = struct {
    counters:IoCounters=.{},
    allocator: std.mem.Allocator,
    io: std.Io,
    lock_file: ?std.Io.File = null,
    lock_nonblocking: bool = false,
    reuse_write_handle: bool = false,
    write_file: ?std.Io.File = null,
    write_path: ?[]u8 = null,
    write_handle_opens: u64 = 0,
    write_handle_reuses: u64 = 0,

    pub fn acquireLock(self: *FileSystem, root: []const u8) !void {
        return self.acquireLockMode(root, .exclusive, self.lock_nonblocking);
    }
    pub fn acquireReadLock(self: *FileSystem, root: []const u8) !void {
        return self.acquireLockMode(root, .shared, self.lock_nonblocking);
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
            .follow_symlinks = false,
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
        errdefer self.releaseLock();
        if (mode == .exclusive) self.syncParentDirectory(path) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
    }
    fn closeWriteHandle(self: *FileSystem) void {
        if (self.write_file) |file| file.close(self.io);
        if (self.write_path) |path| self.allocator.free(path);
        self.write_file = null;
        self.write_path = null;
    }
    fn writerHandle(self: *FileSystem, path: []const u8) !std.Io.File {
        if (self.write_file) |file| {
            if (std.mem.eql(u8, self.write_path.?, path)) {
                self.write_handle_reuses +|= 1;
                return file;
            }
        }
        self.closeWriteHandle();
        const owned = try self.allocator.dupe(u8, path);
        errdefer self.allocator.free(owned);
        const file = try std.Io.Dir.cwd().openFile(self.io, path, .{ .mode = .read_write, .lock = .exclusive, .follow_symlinks = false });
        self.write_path = owned;
        self.write_file = file;
        self.write_handle_opens +|= 1;
        return file;
    }
    pub fn releaseLock(self: *FileSystem) void {
        self.closeWriteHandle();
        if (self.lock_file) |file| file.close(self.io);
        self.lock_file = null;
    }
    pub fn segmentCount(self: *FileSystem, root: []const u8) !u64 {
        const path = try self.allocator.print("{s}/segments", .{root});
        defer self.allocator.free(path);
        const directory_stat = try std.Io.Dir.cwd().statFile(self.io, path, .{ .follow_symlinks = false });
        if (directory_stat.kind != .directory) return error.InvalidSegmentDirectory;
        var dir = try std.Io.Dir.cwd().openDir(self.io, path, .{ .iterate = true, .follow_symlinks = false });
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
        self.counters.read_calls +|= 1;
        const file = std.Io.Dir.cwd().openFile(self.io, path, .{ .follow_symlinks = false }) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };
        defer file.close(self.io);
        const size = (try file.stat(self.io)).size;
        if (size > 64 * 1024 * 1024) return error.FileTooLarge;
        const bytes = try self.allocator.alloc(u8, @intCast(size));
        errdefer self.allocator.free(bytes);
        if (try file.readPositionalAll(self.io, bytes, 0) != bytes.len) return error.UnexpectedEndOfFile;
        self.counters.read_bytes +|= bytes.len;
        return bytes;
    }
    pub fn create(self: *FileSystem, path: []const u8) !void {
        self.closeWriteHandle();
        const file = try std.Io.Dir.cwd().createFile(self.io, path, .{ .exclusive = true, .read = true, .lock = .exclusive });
        file.close(self.io);
        const is_segment = std.mem.indexOf(u8, path, "/segments/segment-") != null;
        if (is_segment) crash_hook.hit("segment-file-created");
        self.syncParentDirectory(path) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
        if (is_segment) crash_hook.hit("segment-directory-synced");
    }
    pub fn writeAt(self: *FileSystem, path: []const u8, offset: u64, bytes: []const u8) !void {
        self.counters.write_calls +|= 1;
        if (self.reuse_write_handle and self.lock_file != null) {
            const file = try self.writerHandle(path);
            try file.writePositionalAll(self.io, bytes, offset);
            self.counters.wal_write_bytes +|= bytes.len;
            return;
        }
        self.write_handle_opens +|= 1;
        const file = try std.Io.Dir.cwd().openFile(self.io, path, .{ .mode = .read_write, .lock = .exclusive, .follow_symlinks = false });
        defer file.close(self.io);
        try file.writePositionalAll(self.io, bytes, offset);
        self.counters.wal_write_bytes +|= bytes.len;
    }
    pub fn truncate(self: *FileSystem, path: []const u8, length: u64) !void {
        self.counters.truncate_calls +|= 1;
        self.closeWriteHandle();
        const file = try std.Io.Dir.cwd().openFile(self.io, path, .{ .mode = .read_write, .lock = .exclusive, .follow_symlinks = false });
        defer file.close(self.io);
        try file.setLength(self.io, length);
        self.counters.file_sync_calls +|= 1;
        try file.sync(self.io);
    }
    pub fn atomicWrite(self: *FileSystem, path: []const u8, bytes: []const u8) !void {
        self.counters.atomic_writes +|= 1;
        const is_image = std.mem.indexOf(u8, path, "catalog-") != null;
        var atomic = try std.Io.Dir.cwd().createFileAtomic(self.io, path, .{ .replace = true });
        defer atomic.deinit(self.io);
        try atomic.file.writePositionalAll(self.io, bytes, 0);
        self.counters.derived_write_bytes +|= bytes.len;
        if (is_image) crash_hook.hit("image-temp-written") else crash_hook.hit("checkpoint-temp-written");
        self.counters.file_sync_calls +|= 1;
        try atomic.file.sync(self.io);
        if (is_image) crash_hook.hit("image-temp-synced") else crash_hook.hit("checkpoint-temp-synced");
        try atomic.replace(self.io);
        if (is_image) crash_hook.hit("image-renamed") else crash_hook.hit("checkpoint-renamed");
        self.syncParentDirectory(path) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
        if (is_image) crash_hook.hit("image-directory-synced") else crash_hook.hit("checkpoint-directory-synced");
    }
    pub fn syncDirectory(self: *FileSystem, path: []const u8) !void {
        self.counters.directory_sync_calls +|= 1;
        try durability.syncDirectory(self.allocator, path);
    }
    pub fn syncParentDirectory(self: *FileSystem, path: []const u8) !void {
        self.counters.directory_sync_calls +|= 1;
        try durability.syncParentDirectory(self.allocator, path);
    }
    pub fn sync(self: *FileSystem, path: []const u8) !void {
        self.counters.file_sync_calls +|= 1;
        if (self.reuse_write_handle and self.lock_file != null) {
            const file = try self.writerHandle(path);
            defer self.closeWriteHandle(); // release segment lock after durable commit/rotation
            return file.sync(self.io);
        }
        self.write_handle_opens +|= 1;
        const file = try std.Io.Dir.cwd().openFile(self.io, path, .{ .mode = .read_write, .lock = .exclusive, .follow_symlinks = false });
        defer file.close(self.io);
        try file.sync(self.io);
    }
};

/// Deterministic in-memory backend used by the real LogStore implementation in tests.
pub const MemoryFault = struct {
    pub const FaultKind = enum { create, write, file_sync, directory_sync, rename, link, truncate, remove };
    pub const FaultSchedule = struct {
        seed: u64,
        operation_index: usize,
        kind: FaultKind,
        after_effect: bool = false,
    };

    allocator: std.mem.Allocator,
    files: std.StringHashMap(std.ArrayList(u8)),
    // Durable bytes and durable names are deliberately separate. A synced
    // inode may exist without a durable directory entry, and vice versa.
    durable: std.StringHashMap([]u8),
    durable_entries: std.StringHashMap(void),
    pending_renames: std.StringHashMap([]u8),
    pending_links: std.StringHashMap([]u8),
    fail_after_bytes: ?usize = null,
    max_write_size: usize = std.math.maxInt(usize),
    fail_sync: bool = false,
    fail_sync_after_effect: bool = false,
    fail_rename: bool = false,
    fail_rename_after_effect: bool = false,
    fail_link: bool = false,
    fail_link_after_effect: bool = false,
    fail_truncate: bool = false,
    fail_truncate_after_effect: bool = false,
    fail_remove: bool = false,
    fail_remove_after_effect: bool = false,
    fail_directory_sync: bool = false,
    directory_sync_failure_persists_changes: bool = false,
    directory_sync_fail_after: ?usize = null,
    directory_sync_count: usize = 0,
    written: usize = 0,
    fault_seed: u64 = 0,
    fault_schedule: ?FaultSchedule = null,
    operation_index: usize = 0,
    fault_events: usize = 0,
    atomic_temp_counter: u64 = 1,

    pub fn init(allocator: std.mem.Allocator) MemoryFault {
        return .{
            .allocator = allocator,
            .files = std.StringHashMap(std.ArrayList(u8)).init(allocator),
            .durable = std.StringHashMap([]u8).init(allocator),
            .durable_entries = std.StringHashMap(void).init(allocator),
            .pending_renames = std.StringHashMap([]u8).init(allocator),
            .pending_links = std.StringHashMap([]u8).init(allocator),
        };
    }

    fn takeScheduledFault(self: *MemoryFault, kind: FaultKind) ?bool {
        const index = self.operation_index;
        self.operation_index += 1;
        const schedule = self.fault_schedule orelse return null;
        if (schedule.operation_index != index or schedule.kind != kind) return null;
        self.fault_schedule = null;
        self.fault_events += 1;
        std.debug.print("MemoryFault seed=0x{x} operation={d} kind={s} outcome={s}\n", .{
            schedule.seed,
            index,
            @tagName(kind),
            if (schedule.after_effect) "after-effect" else "before-effect",
        });
        return schedule.after_effect;
    }

    /// Schedule one fault at an exact operation index and kind. The seed is
    /// retained in diagnostics so a failing schedule can be reproduced.
    pub fn setFaultSchedule(self: *MemoryFault, seed: u64, operation_index: usize, kind: FaultKind, after_effect: bool) void {
        self.fault_seed = seed;
        self.operation_index = 0;
        self.fault_schedule = .{
            .seed = seed,
            .operation_index = operation_index,
            .kind = kind,
            .after_effect = after_effect,
        };
    }

    /// Derive a reproducible fault from a seed and an explicit low-level
    /// operation trace. The selected kind is taken from the selected trace
    /// position, so a generated schedule always targets a real operation.
    pub fn setSeededOperationFault(self: *MemoryFault, seed: u64, operation_trace: []const FaultKind) void {
        if (operation_trace.len == 0) {
            self.fault_schedule = null;
            return;
        }
        var z = seed +% 0x9e3779b97f4a7c15;
        z = (z ^ (z >> 30)) *% 0xbf58476d1ce4e5b9;
        z = (z ^ (z >> 27)) *% 0x94d049bb133111eb;
        z ^= z >> 31;
        const index: usize = @intCast(z % @as(u64, @intCast(operation_trace.len)));
        self.setFaultSchedule(seed, index, operation_trace[index], (z & 1) != 0);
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
        self.fail_sync_after_effect = false;
        self.fail_rename = false;
        self.fail_rename_after_effect = false;
        self.fail_link = false;
        self.fail_link_after_effect = false;
        self.fail_truncate = false;
        self.fail_truncate_after_effect = false;
        self.fail_remove = false;
        self.fail_remove_after_effect = false;
        self.fail_directory_sync = false;
        self.directory_sync_failure_persists_changes = false;
        self.directory_sync_fail_after = null;
        self.max_write_size = std.math.maxInt(usize);
        self.fault_schedule = null;
        self.operation_index = 0;
        self.fault_events = 0;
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

        var eit = self.durable_entries.keyIterator();
        while (eit.next()) |key| self.allocator.free(key.*);
        self.durable_entries.deinit();

        var pit = self.pending_renames.iterator();
        while (pit.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.*);
        }
        self.pending_renames.deinit();

        var lit = self.pending_links.iterator();
        while (lit.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.*);
        }
        self.pending_links.deinit();
    }

    fn get(self: *MemoryFault, path: []const u8) !*std.ArrayList(u8) {
        const entry = try self.files.getOrPut(path);
        if (!entry.found_existing) {
            entry.key_ptr.* = try self.allocator.dupe(u8, path);
            entry.value_ptr.* = .empty;
        }
        return entry.value_ptr;
    }

    fn isDirectChild(path: []const u8, directory: []const u8) bool {
        const index = std.mem.lastIndexOfScalar(u8, path, '/');
        const parent = if (index == null) "." else if (index.? == 0) "/" else path[0..index.?];
        return std.mem.eql(u8, parent, directory);
    }

    fn replaceDurableBytes(self: *MemoryFault, path: []const u8, bytes: []const u8) !void {
        const copy = try self.allocator.dupe(u8, bytes);
        if (self.durable.fetchRemove(path)) |old| {
            self.allocator.free(old.key);
            self.allocator.free(old.value);
        }
        try self.durable.put(try self.allocator.dupe(u8, path), copy);
    }

    fn persistDirectory(self: *MemoryFault, directory: []const u8) !void {
        var pending_to_remove: std.ArrayList([]u8) = .empty;
        defer {
            for (pending_to_remove.items) |key| self.allocator.free(key);
            pending_to_remove.deinit(self.allocator);
        }

        var pending_it = self.pending_renames.iterator();
        while (pending_it.next()) |entry| {
            const target = entry.key_ptr.*;
            if (!isDirectChild(target, directory)) continue;
            const temp = entry.value_ptr.*;
            if (self.durable.fetchRemove(temp)) |temp_bytes| {
                if (self.durable.fetchRemove(target)) |old_target| {
                    self.allocator.free(old_target.key);
                    self.allocator.free(old_target.value);
                }
                try self.durable.put(try self.allocator.dupe(u8, target), temp_bytes.value);
                self.allocator.free(temp_bytes.key);
            }
            try pending_to_remove.append(self.allocator, try self.allocator.dupe(u8, target));
        }
        for (pending_to_remove.items) |target| {
            if (self.pending_renames.fetchRemove(target)) |old| {
                self.allocator.free(old.key);
                self.allocator.free(old.value);
            }
        }

        var links_to_remove: std.ArrayList([]u8) = .empty;
        defer {
            for (links_to_remove.items) |key| self.allocator.free(key);
            links_to_remove.deinit(self.allocator);
        }
        var pending_links_it = self.pending_links.iterator();
        while (pending_links_it.next()) |entry| {
            const target = entry.key_ptr.*;
            if (!isDirectChild(target, directory)) continue;
            const source = entry.value_ptr.*;
            if (self.durable.get(source)) |source_bytes| {
                try self.replaceDurableBytes(target, source_bytes);
            }
            try links_to_remove.append(self.allocator, try self.allocator.dupe(u8, target));
        }
        for (links_to_remove.items) |target| {
            if (self.pending_links.fetchRemove(target)) |old| {
                self.allocator.free(old.key);
                self.allocator.free(old.value);
            }
        }

        var stale_entries: std.ArrayList([]u8) = .empty;
        defer {
            for (stale_entries.items) |key| self.allocator.free(key);
            stale_entries.deinit(self.allocator);
        }
        var durable_it = self.durable_entries.keyIterator();
        while (durable_it.next()) |key| {
            if (isDirectChild(key.*, directory) and !self.files.contains(key.*)) {
                try stale_entries.append(self.allocator, try self.allocator.dupe(u8, key.*));
            }
        }
        for (stale_entries.items) |key| {
            if (self.durable_entries.fetchRemove(key)) |old| self.allocator.free(old.key);
        }

        var live_it = self.files.keyIterator();
        while (live_it.next()) |key| {
            if (!isDirectChild(key.*, directory) or self.durable_entries.contains(key.*)) continue;
            try self.durable_entries.put(try self.allocator.dupe(u8, key.*), {});
        }
    }

    fn temporaryPath(self: *MemoryFault, path: []const u8) ![]u8 {
        const index = std.mem.lastIndexOfScalar(u8, path, '/');
        const parent = if (index == null) "." else if (index.? == 0) "/" else path[0..index.?];
        const raw = try self.allocator.print("{x}", .{self.atomic_temp_counter});
        defer self.allocator.free(raw);
        self.atomic_temp_counter +%= 1;
        const name = try self.allocator.alloc(u8, 16);
        @memset(name, '0');
        @memcpy(name[16 - raw.len ..], raw);
        defer self.allocator.free(name);
        return if (std.mem.eql(u8, parent, "/"))
            try self.allocator.print("/{s}", .{name})
        else
            try self.allocator.print("{s}/{s}", .{ parent, name });
    }

    pub fn acquireLock(_: *MemoryFault, _: []const u8) !void {}
    pub fn acquireReadLock(_: *MemoryFault, _: []const u8) !void {}
    pub fn tryAcquireLock(_: *MemoryFault, _: []const u8) !void {}
    pub fn releaseLock(_: *MemoryFault) void {}

    pub fn syncDirectory(self: *MemoryFault, path: []const u8) !void {
        const scheduled = self.takeScheduledFault(.directory_sync);
        const threshold_failed = if (self.directory_sync_fail_after) |limit| self.directory_sync_count >= limit else false;
        const failed = self.fail_directory_sync or threshold_failed or scheduled != null;
        const after_effect = (scheduled != null and scheduled.?) or (failed and self.directory_sync_failure_persists_changes);
        self.directory_sync_count += 1;
        if (!failed or after_effect) try self.persistDirectory(path);
        if (failed) return error.InjectedDirectorySyncFailure;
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
        const scheduled = self.takeScheduledFault(.create);
        if (self.files.contains(path)) return error.PathAlreadyExists;
        if (scheduled != null and !scheduled.?) return error.InjectedCreateFailure;
        _ = try self.get(path);
        if (scheduled != null) return error.InjectedCreateFailure;
        try self.syncParentDirectory(path);
        try self.sync(path);
    }

    pub fn writeAt(self: *MemoryFault, path: []const u8, offset: u64, bytes: []const u8) !void {
        const scheduled = self.takeScheduledFault(.write);
        if (scheduled != null and !scheduled.?) return error.InjectedWriteFailure;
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
        if (scheduled != null) return error.InjectedWriteFailure;
    }

    pub fn truncate(self: *MemoryFault, path: []const u8, length: u64) !void {
        const scheduled = self.takeScheduledFault(.truncate);
        const failed = self.fail_truncate or self.fail_truncate_after_effect or scheduled != null;
        const after_effect = self.fail_truncate_after_effect or (scheduled != null and scheduled.?);
        if (failed and !after_effect) return error.InjectedTruncateFailure;
        const target = self.files.getPtr(path) orelse return error.FileNotFound;
        const n: usize = @intCast(length);
        if (n > target.items.len) return error.InvalidTruncate;
        target.shrinkRetainingCapacity(n);
        if (failed) return error.InjectedTruncateFailure;
        try self.sync(path);
    }

    pub fn remove(self: *MemoryFault, path: []const u8) !void {
        const scheduled = self.takeScheduledFault(.remove);
        const failed = self.fail_remove or self.fail_remove_after_effect or scheduled != null;
        const after_effect = self.fail_remove_after_effect or (scheduled != null and scheduled.?);
        if (failed and !after_effect) return error.InjectedRemoveFailure;
        const live = self.files.fetchRemove(path) orelse return error.FileNotFound;
        self.allocator.free(live.key);
        var list = live.value;
        list.deinit(self.allocator);
        if (failed) return error.InjectedRemoveFailure;
        try self.syncParentDirectory(path);
    }

    pub fn renamePath(self: *MemoryFault, source_path: []const u8, target_path: []const u8) !void {
        const scheduled = self.takeScheduledFault(.rename);
        if (self.fail_rename or (scheduled != null and !scheduled.?)) return error.InjectedRenameFailure;

        const source = self.files.fetchRemove(source_path) orelse return error.FileNotFound;
        if (self.files.fetchRemove(target_path)) |old| {
            self.allocator.free(old.key);
            var old_list = old.value;
            old_list.deinit(self.allocator);
        }
        try self.files.put(try self.allocator.dupe(u8, target_path), source.value);
        self.allocator.free(source.key);

        if (self.pending_renames.fetchRemove(target_path)) |old| {
            self.allocator.free(old.key);
            self.allocator.free(old.value);
        }
        try self.pending_renames.put(try self.allocator.dupe(u8, target_path), try self.allocator.dupe(u8, source_path));
        if (self.fail_rename_after_effect or (scheduled != null and scheduled.?)) return error.InjectedRenameFailure;
    }

    /// Simulate a same-directory hard link. File bytes are shared by identity
    /// in the real filesystem; this model copies the durable image to the new
    /// name only when the parent directory entry is synced.
    pub fn link(self: *MemoryFault, source_path: []const u8, target_path: []const u8) !void {
        const scheduled = self.takeScheduledFault(.link);
        if (self.fail_link or (scheduled != null and !scheduled.?)) return error.InjectedLinkFailure;
        if (self.files.contains(target_path)) return error.PathAlreadyExists;
        const source = self.files.get(source_path) orelse return error.FileNotFound;
        var copy: std.ArrayList(u8) = .empty;
        errdefer copy.deinit(self.allocator);
        try copy.appendSlice(self.allocator, source.items);
        try self.files.put(try self.allocator.dupe(u8, target_path), copy);
        // ArrayList ownership moved into files; prevent errdefer from freeing
        // the same allocation when an after-effect fault is returned below.
        copy = .empty;
        if (self.pending_links.fetchRemove(target_path)) |old| {
            self.allocator.free(old.key);
            self.allocator.free(old.value);
        }
        try self.pending_links.put(try self.allocator.dupe(u8, target_path), try self.allocator.dupe(u8, source_path));
        if (self.fail_link_after_effect or (scheduled != null and scheduled.?)) return error.InjectedLinkFailure;
    }

    pub fn atomicWrite(self: *MemoryFault, path: []const u8, bytes: []const u8) !void {
        const temp = try self.temporaryPath(path);
        defer self.allocator.free(temp);
        try self.create(temp);
        try self.writeAt(temp, 0, bytes);
        try self.sync(temp);
        try self.renamePath(temp, path);
        try self.syncParentDirectory(path);
    }

    pub fn sync(self: *MemoryFault, path: []const u8) !void {
        const scheduled = self.takeScheduledFault(.file_sync);
        const failed = self.fail_sync or self.fail_sync_after_effect or scheduled != null;
        const after_effect = self.fail_sync_after_effect or (scheduled != null and scheduled.?);
        if (failed and !after_effect) return error.InjectedSyncFailure;
        const target = self.files.get(path) orelse return error.FileNotFound;
        try self.replaceDurableBytes(path, target.items);
        if (failed) return error.InjectedSyncFailure;
    }

    /// Explicit namespace-loss fault: durable bytes remain, but the name does not.
    pub fn loseDirectoryEntry(self: *MemoryFault, path: []const u8) !void {
        const entry = self.durable_entries.fetchRemove(path) orelse return error.FileNotFound;
        self.allocator.free(entry.key);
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

    /// Simulate a crash: only durable names reappear, with the last synced bytes.
    pub fn crash(self: *MemoryFault) !void {
        var it = self.files.iterator();
        while (it.next()) |entry| {
            entry.value_ptr.deinit(self.allocator);
            self.allocator.free(entry.key_ptr.*);
        }
        self.files.clearRetainingCapacity();

        var names = self.durable_entries.keyIterator();
        while (names.next()) |path| {
            var list: std.ArrayList(u8) = .empty;
            if (self.durable.get(path.*)) |bytes| try list.appendSlice(self.allocator, bytes);
            try self.files.put(try self.allocator.dupe(u8, path.*), list);
        }

        var pending = self.pending_renames.iterator();
        while (pending.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.*);
        }
        self.pending_renames.clearRetainingCapacity();
        var links = self.pending_links.iterator();
        while (links.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.*);
        }
        self.pending_links.clearRetainingCapacity();
        self.written = 0;
        self.operation_index = 0;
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


test "MemoryFault separates durable directory entries from durable file bytes" {
    const a = std.testing.allocator;
    var backend = MemoryFault.init(a);
    defer backend.deinit();
    try backend.create("state/entry");
    try backend.writeAt("state/entry", 0, "not-yet-synced");
    try backend.crash();

    const restored = (try backend.readAll("state/entry")).?;
    defer a.free(restored);
    try std.testing.expectEqual(@as(usize, 0), restored.len);
    try std.testing.expect(backend.durable_entries.contains("state/entry"));
}

test "rename failure after effect keeps the old durable name until directory sync" {
    const a = std.testing.allocator;
    var backend = MemoryFault.init(a);
    defer backend.deinit();
    try backend.atomicWrite("state/catalog.bin", "old");
    backend.fail_rename_after_effect = true;
    try std.testing.expectError(error.InjectedRenameFailure, backend.atomicWrite("state/catalog.bin", "new"));
    try backend.crash();

    const restored = (try backend.readAll("state/catalog.bin")).?;
    defer a.free(restored);
    try std.testing.expectEqualStrings("old", restored);
    var found_temporary = false;
    var it = backend.files.keyIterator();
    while (it.next()) |path| {
        if (std.mem.lastIndexOfScalar(u8, path.*, '/')) |slash| {
            const name = path.*[slash + 1 ..];
            if (name.len == 16 and std.mem.startsWith(u8, name, "000000")) found_temporary = true;
        }
    }
    try std.testing.expect(found_temporary);
}

test "directory sync failure may persist the new name before returning an error" {
    const a = std.testing.allocator;
    var backend = MemoryFault.init(a);
    defer backend.deinit();
    try backend.atomicWrite("state/catalog.bin", "old");
    try backend.crash();

    backend.directory_sync_fail_after = backend.directory_sync_count + 1;
    backend.directory_sync_failure_persists_changes = true;
    try std.testing.expectError(error.InjectedDirectorySyncFailure, backend.atomicWrite("state/catalog.bin", "new"));
    try backend.crash();

    const restored = (try backend.readAll("state/catalog.bin")).?;
    defer a.free(restored);
    try std.testing.expectEqualStrings("new", restored);
}

test "create and write after-effect failures are visible only until crash" {
    const a = std.testing.allocator;
    var backend = MemoryFault.init(a);
    defer backend.deinit();

    backend.setFaultSchedule(0x1001, 0, .create, true);
    try std.testing.expectError(error.InjectedCreateFailure, backend.create("state/new"));
    try std.testing.expect(backend.files.contains("state/new"));
    try backend.crash();
    try std.testing.expect((try backend.readAll("state/new")) == null);

    try backend.create("state/file");
    try backend.writeAt("state/file", 0, "old");
    try backend.sync("state/file");
    backend.clearFaults();
    backend.setFaultSchedule(0x1002, 0, .write, true);
    try std.testing.expectError(error.InjectedWriteFailure, backend.writeAt("state/file", 3, "-new"));
    const live = (try backend.readAll("state/file")).?;
    defer a.free(live);
    try std.testing.expectEqualStrings("old-new", live);
    try backend.crash();

    const restored = (try backend.readAll("state/file")).?;
    defer a.free(restored);
    try std.testing.expectEqualStrings("old", restored);
}

test "file sync failure after effect may preserve the new durable bytes" {
    const a = std.testing.allocator;
    var backend = MemoryFault.init(a);
    defer backend.deinit();
    try backend.create("state/file");
    try backend.writeAt("state/file", 0, "new-bytes");
    backend.fail_sync_after_effect = true;
    try std.testing.expectError(error.InjectedSyncFailure, backend.sync("state/file"));
    try backend.crash();

    const restored = (try backend.readAll("state/file")).?;
    defer a.free(restored);
    try std.testing.expectEqualStrings("new-bytes", restored);
}

test "truncate and remove after-effect failures restore the prior durable entry" {
    const a = std.testing.allocator;
    var backend = MemoryFault.init(a);
    defer backend.deinit();
    try backend.atomicWrite("state/file", "original");
    backend.fail_truncate_after_effect = true;
    try std.testing.expectError(error.InjectedTruncateFailure, backend.truncate("state/file", 3));
    try backend.crash();

    const after_truncate = (try backend.readAll("state/file")).?;
    defer a.free(after_truncate);
    try std.testing.expectEqualStrings("original", after_truncate);

    backend.fail_truncate_after_effect = false;
    backend.fail_remove_after_effect = true;
    try std.testing.expectError(error.InjectedRemoveFailure, backend.remove("state/file"));
    try backend.crash();
    const after_remove = (try backend.readAll("state/file")).?;
    defer a.free(after_remove);
    try std.testing.expectEqualStrings("original", after_remove);
}

test "hard link target appears only after durable directory sync" {
    const a = std.testing.allocator;
    var backend = MemoryFault.init(a);
    defer backend.deinit();
    try backend.atomicWrite("objects/ab/source", "immutable-content");

    backend.fail_link_after_effect = true;
    try std.testing.expectError(error.InjectedLinkFailure, backend.link("objects/ab/source", "objects/ab/target"));
    try backend.crash();
    try std.testing.expect((try backend.readAll("objects/ab/target")) == null);
    const source = (try backend.readAll("objects/ab/source")).?;
    defer a.free(source);
    try std.testing.expectEqualStrings("immutable-content", source);

    backend.fail_link_after_effect = false;
    try backend.link("objects/ab/source", "objects/ab/target");
    backend.directory_sync_fail_after = backend.directory_sync_count;
    backend.directory_sync_failure_persists_changes = true;
    try std.testing.expectError(error.InjectedDirectorySyncFailure, backend.syncDirectory("objects/ab"));
    try backend.crash();

    const linked = (try backend.readAll("objects/ab/target")).?;
    defer a.free(linked);
    try std.testing.expectEqualStrings("immutable-content", linked);
}

test "lost durable directory entry leaves only an unreachable durable inode" {
    const a = std.testing.allocator;
    var backend = MemoryFault.init(a);
    defer backend.deinit();
    try backend.atomicWrite("state/lost", "durable-bytes");
    try std.testing.expect(backend.durable.contains("state/lost"));
    try std.testing.expect(backend.durable_entries.contains("state/lost"));

    try backend.loseDirectoryEntry("state/lost");
    try std.testing.expect(backend.durable.contains("state/lost"));
    try std.testing.expect(!backend.durable_entries.contains("state/lost"));
    try backend.crash();

    try std.testing.expect((try backend.readAll("state/lost")) == null);
    try std.testing.expect(backend.durable.contains("state/lost"));
}

test "seeded operation faults hit reproducible trace positions and kinds" {
    const a = std.testing.allocator;
    const trace = [_]MemoryFault.FaultKind{
        .create, .directory_sync, .file_sync, .write, .file_sync,
        .directory_sync, .rename, .directory_sync, .link, .directory_sync,
        .truncate, .file_sync, .remove, .directory_sync,
    };
    var seen_kinds: [8]bool = @splat(false);
    var seen_outcomes: [2]bool = @splat(false);

    for (0..64) |seed_value| {
        var backend = MemoryFault.init(a);
        defer backend.deinit();
        try backend.create("state/existing");
        try backend.writeAt("state/existing", 0, "original");
        try backend.sync("state/existing");
        try backend.create("state/temp");
        try backend.writeAt("state/temp", 0, "temp");
        try backend.sync("state/temp");
        backend.clearFaults();

        backend.setSeededOperationFault(@intCast(seed_value), &trace);
        const plan = backend.fault_schedule.?;
        try std.testing.expectEqual(trace[plan.operation_index], plan.kind);
        seen_kinds[@intFromEnum(plan.kind)] = true;
        seen_outcomes[if (plan.after_effect) 1 else 0] = true;

        var injected = false;
        for (0..10) |step| {
            const result: anyerror!void = switch (step) {
                0 => backend.create("state/new"),
                1 => backend.writeAt("state/existing", 8, "x"),
                2 => backend.sync("state/existing"),
                3 => backend.syncDirectory("state"),
                4 => backend.renamePath("state/temp", "state/renamed"),
                5 => backend.syncDirectory("state"),
                6 => backend.link("state/existing", "state/linked"),
                7 => backend.syncDirectory("state"),
                8 => backend.truncate("state/existing", 0),
                9 => backend.remove("state/renamed"),
                else => unreachable,
            };
            if (result) |_| {} else |err| {
                try std.testing.expectEqualStrings(switch (plan.kind) {
                    .create => "InjectedCreateFailure",
                    .write => "InjectedWriteFailure",
                    .file_sync => "InjectedSyncFailure",
                    .directory_sync => "InjectedDirectorySyncFailure",
                    .rename => "InjectedRenameFailure",
                    .link => "InjectedLinkFailure",
                    .truncate => "InjectedTruncateFailure",
                    .remove => "InjectedRemoveFailure",
                }, @errorName(err));
                injected = true;
                break;
            }
        }
        try std.testing.expect(injected);
        try std.testing.expectEqual(@as(usize, 1), backend.fault_events);
    }

    for (seen_kinds) |seen| try std.testing.expect(seen);
    for (seen_outcomes) |seen| try std.testing.expect(seen);
}


test "segment enumeration rejects a symlink directory" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/symlink-segments", .{tmp.sub_path});
    defer a.free(root);
    const real_dir = try std.fmt.allocPrint(a, "{s}/real-segments", .{root});
    defer a.free(real_dir);
    const link_path = try std.fmt.allocPrint(a, "{s}/segments", .{root});
    defer a.free(link_path);
    try std.Io.Dir.cwd().createDirPath(std.testing.io, real_dir);
    try std.Io.Dir.cwd().symLink(std.testing.io, real_dir, link_path, .{});

    var fs = FileSystem{ .allocator = a, .io = std.testing.io };
    try std.testing.expectError(error.InvalidSegmentDirectory, fs.segmentCount(root));
}
