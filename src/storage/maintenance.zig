const std = @import("std");
const Engine = @import("../engine.zig").Engine;
const ids = @import("../core/ids.zig");
const objects = @import("object_store.zig");
const ContentStore = @import("content_store.zig").Store;
const compaction = @import("compaction.zig");
const durability = @import("durability.zig");
const crash = @import("crash_hook.zig");
const Sha = std.crypto.hash.sha2.Sha256;
const A = std.mem.Allocator;
pub const max_actions = 65536;
pub const Mode = enum { gc, cleanup, compact };
pub const Action = struct {
    path: []u8, before_bytes: u64, after_bytes: u64, before_hash: [32]u8, after_hash: [32]u8 = @splat(0),
};
pub const Plan = struct {
    allocator: A, mode: Mode, actions: std.ArrayList(Action) = .empty,
    token: [64]u8 = undefined, reclaim_bytes: u64 = 0, growth_bytes: u64 = 0,
    pub fn deinit(self: *Plan) void {
        for (self.actions.items) |action| self.allocator.free(action.path);
        self.actions.deinit(self.allocator);
    }
    fn add(self: *Plan, relative: []const u8, before: u64, after: u64, old_hash: [32]u8, new_hash: [32]u8) !void {
        if (self.actions.items.len >= max_actions) return error.MaintenancePlanLimit;
        const path = try self.allocator.dupe(u8, relative);
        errdefer self.allocator.free(path);
        try self.actions.append(self.allocator, .{ .path = path, .before_bytes = before, .after_bytes = after, .before_hash = old_hash, .after_hash = new_hash });
        if (before >= after) self.reclaim_bytes += before - after else self.growth_bytes += after - before;
    }
};
fn less(_: void, x: Action, y: Action) bool { return std.mem.order(u8, x.path, y.path) == .lt; }
fn hash(bytes: []const u8) [32]u8 { var out: [32]u8 = undefined; Sha.hash(bytes, &out, .{}); return out; }
fn updateInt(h: *Sha, n: u64) void { var b: [8]u8 = undefined; std.mem.writeInt(u64, &b, n, .little); h.update(&b); }
fn updateSlice(h: *Sha, b: []const u8) void { updateInt(h, b.len); h.update(b); }
fn finalize(engine: *Engine, draft: *Plan) void {
    std.mem.sort(Action, draft.actions.items, {}, less);
    var h = Sha.init(.{});
    h.update("KokoB/maintenance/v1");
    updateSlice(&h, engine.root);
    updateSlice(&h, @tagName(draft.mode));
    h.update(&engine.log.previous_digest);
    updateInt(&h, engine.log.next_sequence);
    for (draft.actions.items) |action| {
        updateSlice(&h, action.path); updateInt(&h, action.before_bytes); updateInt(&h, action.after_bytes);
        h.update(&action.before_hash); h.update(&action.after_hash);
    }
    var digest: [32]u8 = undefined;
    h.final(&digest);
    draft.token = std.fmt.bytesToHex(digest, .lower);
}

const Fingerprint = struct { size: u64, digest: [32]u8 };
fn fingerprint(io: std.Io, file: std.Io.File) !Fingerprint {
    const size = (try file.stat(io)).size;
    if (size > objects.max_object_bytes) return error.MaintenanceFileLimit;
    var h = Sha.init(.{});
    var buffer: [64 * 1024]u8 = undefined;
    var offset: u64 = 0;
    while (offset < size) {
        const n: usize = @intCast(@min(size - offset, buffer.len));
        if (try file.readPositionalAll(io, buffer[0..n], offset) != n) return error.SourceChanged;
        h.update(buffer[0..n]); offset += n;
    }
    if ((try file.stat(io)).size != size) return error.SourceChanged;
    var digest: [32]u8 = undefined; h.final(&digest);
    return .{ .size = size, .digest = digest };
}
fn candidate(engine: *Engine, draft: *Plan, dir: *std.Io.Dir, folder: []const u8, name: []const u8) !void {
    const file = try dir.openFile(engine.io, name, .{ .allow_directory = false, .follow_symlinks = false });
    defer file.close(engine.io);
    const fp = try fingerprint(engine.io, file);
    const path = try engine.allocator.print("{s}/{s}", .{folder, name}); defer engine.allocator.free(path);
    try draft.add(path, fp.size, 0, fp.digest, @splat(0));
}

fn scanFolder(engine: *Engine, draft: *Plan, roots: *const std.StringHashMap(bool), relative: []const u8) !void {
    const a = engine.allocator;
    const path = try a.print("{s}/{s}", .{engine.root, relative}); defer a.free(path);
    var dir = std.Io.Dir.cwd().openDir(engine.io, path, .{ .iterate = true, .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer dir.close(engine.io);
    var it = dir.iterate();
    while (try it.next(engine.io)) |entry| {
        if (entry.kind != .file) continue;
        if (draft.mode == .cleanup) {
            if (Engine.isAtomicTemporaryName(entry.name)) try candidate(engine, draft, &dir, relative, entry.name);
        } else if (draft.mode == .gc and std.mem.eql(u8, relative, "manifests")) {
            if (entry.name.len == 69 and std.mem.endsWith(u8, entry.name, ".kobm") and Engine.isHex(entry.name[0..64]) and !roots.contains(entry.name[0..64]))
                try candidate(engine, draft, &dir, relative, entry.name);
        } else if (draft.mode == .gc and std.mem.startsWith(u8, relative, "objects/")) {
            if (entry.name.len == 64 and Engine.isHex(entry.name) and std.mem.eql(u8, relative[8..], entry.name[0..2]) and !roots.contains(entry.name))
                try candidate(engine, draft, &dir, relative, entry.name);
        }
    }
}

fn scanObjects(engine: *Engine, draft: *Plan, roots: *const std.StringHashMap(bool)) !void {
    const a = engine.allocator;
    const folder = try a.print("{s}/objects", .{engine.root}); defer a.free(folder);
    var dir = try std.Io.Dir.cwd().openDir(engine.io, folder, .{ .iterate = true, .follow_symlinks = false }); defer dir.close(engine.io);
    var it = dir.iterate();
    while (try it.next(engine.io)) |entry| {
        if (entry.kind != .directory or entry.name.len != 2 or !Engine.isHex(entry.name)) continue;
        const relative = try a.print("objects/{s}", .{entry.name}); defer a.free(relative);
        try scanFolder(engine, draft, roots, relative);
    }
}

fn openPacked(engine: *Engine) !?ContentStore {
    return ContentStore.openReadOnly(engine.allocator, engine.io, engine.root) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
}
fn planPacks(engine: *Engine, draft: *Plan) !void {
    var store = (try openPacked(engine)) orelse return; defer store.deinit();
    var live = try compaction.mark(engine.allocator, engine.io, engine.root, &store); defer live.deinit();
    var id: u64 = 1;
    while (id < store.chunks.next_id) : (id += 1) {
        const path = try store.chunks.path(.{ .number = id }); defer engine.allocator.free(path);
        const before = try store.chunks.readPack(path); defer engine.allocator.free(before);
        const after = try compaction.rewrite(engine.allocator, &store.chunks, &live, id, before); defer engine.allocator.free(after);
        if (std.mem.eql(u8, before, after)) continue;
        const relative = try engine.allocator.print("packs/pack-{d:0>8}.bin", .{id}); defer engine.allocator.free(relative);
        try draft.add(relative, before.len, after.len, hash(before), hash(after));
    }
}
fn requireClean(engine: *Engine) !void {
    if (engine.log.active_transaction) return error.TransactionAlreadyActive;
    if (engine.content) |*store| {
        if (store.chunks.active_batch) return error.WriterBusy;
        if (store.chunks.poisoned) return error.WriterPoisoned;
    }
    const report = try engine.verifyInventory();
    if (report.recovery_required) return error.RecoveryRequired;
    if (report.missing_objects != 0 or report.corrupt_objects != 0 or report.unexpected_entries != 0) return error.MaintenanceIntegrityBlocked;
}

pub fn plan(engine: *Engine, mode: Mode) !Plan {
    try requireClean(engine);
    var roots = try engine.collectRetentionRoots(); defer engine.freeRetentionRoots(&roots);
    var result: Plan = .{ .allocator = engine.allocator, .mode = mode }; errdefer result.deinit();
    switch (mode) {
        .gc => { try scanObjects(engine, &result, &roots); try scanFolder(engine, &result, &roots, "manifests"); },
        .cleanup => {
            try scanObjects(engine, &result, &roots);
            for ([_][]const u8{ "state", "manifests", "packs" }) |folder| try scanFolder(engine, &result, &roots, folder);
        },
        .compact => try planPacks(engine, &result),
    }
    finalize(engine, &result);
    return result;
}

fn deleteAction(engine: *Engine, action: Action) !void {
    const split = std.mem.lastIndexOfScalar(u8, action.path, '/') orelse return error.InvalidMaintenancePath;
    const folder = try engine.allocator.print("{s}/{s}", .{engine.root, action.path[0..split]}); defer engine.allocator.free(folder);
    const name = action.path[split+1..];
    var dir = try std.Io.Dir.cwd().openDir(engine.io, folder, .{ .follow_symlinks = false }); defer dir.close(engine.io);
    const file = try dir.openFile(engine.io, name, .{ .allow_directory = false, .follow_symlinks = false });
    const fp = fingerprint(engine.io, file) catch |err| { file.close(engine.io); return err; };
    file.close(engine.io);
    if (fp.size != action.before_bytes or !std.mem.eql(u8, &fp.digest, &action.before_hash)) return error.MaintenancePlanChanged;
    crash.hit("maintenance_before_unlink");
    try dir.deleteFile(engine.io, name);
    crash.hit("maintenance_unlinked");
    try durability.syncDirectory(engine.allocator, folder);
    crash.hit("maintenance_unlink_synced");
}

fn applyPacks(engine: *Engine, current: *const Plan) !void {
    if (current.actions.items.len == 0) return;
    var store = (try openPacked(engine)) orelse return error.MissingPack; defer store.deinit();
    var live = try compaction.mark(engine.allocator, engine.io, engine.root, &store); defer live.deinit();
    // Establish durable absence of previously swept manifests before reclaiming
    // their chunks. A crash before unlink directory sync may resurrect an
    // orphan manifest; this barrier makes its current absence durable.
    const manifests = try engine.allocator.print("{s}/manifests", .{engine.root});
    defer engine.allocator.free(manifests);
    var manifest_dir = std.Io.Dir.cwd().openDir(engine.io, manifests, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
    if (manifest_dir) |*dir| {
        dir.close(engine.io);
        try durability.syncDirectory(engine.allocator, manifests);
    }
    try durability.syncDirectory(engine.allocator, engine.root);
    for (current.actions.items) |action| {
        const id = try std.fmt.parseInt(u64, action.path["packs/pack-".len..action.path.len-4], 10);
        const path = try store.chunks.path(.{ .number = id }); defer engine.allocator.free(path);
        const old = try store.chunks.readPack(path); defer engine.allocator.free(old);
        const next = try compaction.rewrite(engine.allocator, &store.chunks, &live, id, old); defer engine.allocator.free(next);
        if (old.len != action.before_bytes or next.len != action.after_bytes or
            !std.mem.eql(u8, &hash(old), &action.before_hash) or !std.mem.eql(u8, &hash(next), &action.after_hash)) return error.MaintenancePlanChanged;
        var atomic = try std.Io.Dir.cwd().createFileAtomic(engine.io, path, .{ .replace = true }); defer atomic.deinit(engine.io);
        try atomic.file.writePositionalAll(engine.io, next, 0);
        try atomic.file.sync(engine.io);
        crash.hit("compact_pack_synced");
        try atomic.replace(engine.io);
        crash.hit("compact_pack_replaced");
        try durability.syncParentDirectory(engine.allocator, path);
        crash.hit("compact_pack_directory_synced");
    }
}
pub const Result = struct { actions: usize, reclaim_bytes: u64, growth_bytes: u64 };
/// Never execute a caller-supplied action list. Rebuild under exclusive lock
/// and require the exact dry-run token. Each prefix is independently safe.
pub fn apply(engine: *Engine, mode: Mode, token: []const u8) !Result {
    try engine.requireMaintenanceWriter();
    var current = try plan(engine, mode); defer current.deinit();
    if (!std.mem.eql(u8, &current.token, token)) return error.MaintenancePlanChanged;
    engine.clearContentCache();
    errdefer engine.log.poisoned = true;
    switch (mode) {
        .compact => try applyPacks(engine, &current),
        .gc, .cleanup => for (current.actions.items) |action| try deleteAction(engine, action),
    }
    try requireClean(engine);
    return .{ .actions = current.actions.items.len, .reclaim_bytes = current.reclaim_bytes, .growth_bytes = current.growth_bytes };
}

/// Explicit external repair of a loose representation. Source digest must
/// match; other corruption (packs, manifests, WAL) is never suppressed.
pub fn repairCheckpoints(engine: *Engine) !void {
    try engine.rebuildDerivedCheckpoints();
}

pub fn repairBlob(engine: *Engine, id: ids.BlobId, source: []const u8) !void {
    try engine.requireMaintenanceWriter();
    const file = try std.Io.Dir.cwd().openFile(engine.io, source, .{ .allow_directory = false, .follow_symlinks = false });
    defer file.close(engine.io);
    const hex = std.fmt.bytesToHex(id.sha256, .lower);
    try objects.repairFromHandle(engine.allocator, engine.io, engine.root, &hex, file);
    try objects.verify(engine.allocator, engine.io, engine.root, &hex);
}

pub fn migrateLoose(engine: *Engine, id: ids.BlobId, retire: bool) !void {
    try engine.requireMaintenanceWriter();
    try requireClean(engine);
    const hex = std.fmt.bytesToHex(id.sha256, .lower);
    const path = try objects.objectPath(engine.allocator, engine.root, &hex); defer engine.allocator.free(path);
    const file = try std.Io.Dir.cwd().openFile(engine.io, path, .{ .allow_directory = false, .follow_symlinks = false });
    {
        defer file.close(engine.io);
        try objects.verifyFile(engine.io, file, &hex);
        const store = try engine.contentStore(true);
        const result = try store.putHandle(file, .{}, null);
        if (!std.mem.eql(u8, &result, &id.sha256)) return error.ContentIntegrityFailed;
        try store.verifyId(id);
        try store.syncPublicationDirectories();
    }
    crash.hit("migration_packed_durable");
    if (retire) {
        // Verified packed copy is durable before unlinking the loose copy.
        try std.Io.Dir.cwd().deleteFile(engine.io, path);
        crash.hit("migration_loose_unlinked");
        try durability.syncParentDirectory(engine.allocator, path);
    }
    try requireClean(engine);
}
