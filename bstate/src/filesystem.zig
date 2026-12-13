const std = @import("std");
const runtime = @import("runtime.zig");
const loader = @import("state_load.zig");

pub const max_bytes: u64 = 1024 * 1024 * 1024;

pub const CaptureProfile = struct {
    base_load_ns: u64 = 0,
    inventory_ns: u64 = 0,
    source_hash_ns: u64 = 0,
    stage_ns: u64 = 0,
    capture_ns: u64 = 0,
    verify_ns: u64 = 0,
    final_inventory_ns: u64 = 0,
    final_hash_ns: u64 = 0,
    publish_ns: u64 = 0,
    source_files: usize = 0,
    new_revisions: usize = 0,
    reused_revisions: usize = 0,
};

fn addElapsed(io: std.Io, field: *u64, start: anytype) void {
    const end = std.Io.Clock.awake.now(io);
    field.* += @intCast(start.durationTo(end).nanoseconds);
}

pub fn hashFile(io: std.Io, path: []const u8) ![32]u8 {
    const file = try std.Io.Dir.cwd().openFile(io, path, .{ .allow_directory = false, .follow_symlinks = false });
    defer file.close(io);
    const size = (try file.stat(io)).size;
    if (size > max_bytes) return error.CaptureTooLarge;
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    var buf: [65536]u8 = undefined;
    var offset: u64 = 0;
    while (offset < size) {
        const count: usize = @intCast(@min(size - offset, buf.len));
        const n = try file.readPositionalAll(io, buf[0..count], offset);
        if (n != count) return error.SourceChanged;
        hash.update(buf[0..n]);
        offset += n;
    }
    if ((try file.stat(io)).size != size) return error.SourceChanged;
    return hash.finalResult();
}

/// Trusted local destination only. Root must not exist. On error the
/// incomplete directory is retained for inspection, never reported complete.
pub fn restoreFresh(a: std.mem.Allocator, io: std.Io, rt: *runtime.Runtime, name: []const u8, destination: []const u8) !void {
    const parsed = try loader.load(a, rt, name);
    defer parsed.deinit();
    const cwd = std.Io.Dir.cwd();
    try cwd.createDir(io, destination, .default_dir);
    for (parsed.value.entries) |entry| {
        const output = try std.fs.path.join(a, &.{ destination, entry.key });
        defer a.free(output);
        if (std.fs.path.dirname(output)) |parent| try cwd.createDirPath(io, parent);
        try rt.exportVerified(a, entry.key, entry.revision, entry.sha256, output);
        const digest = try hashFile(io, output);
        const hex = std.fmt.bytesToHex(digest, .lower);
        if (!std.ascii.eqlIgnoreCase(&hex, entry.sha256)) return error.RestoreDigestMismatch;
    }
}

pub fn inventory(a: std.mem.Allocator, io: std.Io, root: []const u8) ![][]const u8 {
    var dir = try std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true, .follow_symlinks = false });
    defer dir.close(io);
    var rows: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (rows.items) |key| a.free(key);
        rows.deinit(a);
    }
    try walk(a, io, dir, "", 0, &rows);
    const Sort = struct {
        fn less(_: void, lhs: []const u8, rhs: []const u8) bool { return std.mem.order(u8, lhs, rhs) == .lt; }
    };
    std.mem.sort([]const u8, rows.items, {}, Sort.less);
    return rows.toOwnedSlice(a);
}

fn walk(a: std.mem.Allocator, io: std.Io, dir: std.Io.Dir, prefix: []const u8, depth: usize, rows: *std.ArrayList([]const u8)) !void {
    if (depth > 64) return error.TreeTooDeep;
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        const key = if (prefix.len == 0) try a.dupe(u8, entry.name) else try std.fmt.allocPrint(a, "{s}/{s}", .{ prefix, entry.name });
        defer a.free(key);
        try runtime.validateKey(key);
        switch (entry.kind) {
            .directory => {
                var sub = try dir.openDir(io, entry.name, .{ .iterate = true, .follow_symlinks = false });
                defer sub.close(io);
                try walk(a, io, sub, key, depth + 1, rows);
            },
            .file => {
                if (rows.items.len >= @import("manifest.zig").max_entries) return error.TooManyEntries;
                if (std.mem.startsWith(u8, key, @import("manifest.zig").internal_manifest_prefix) and
                    (key.len == @import("manifest.zig").internal_manifest_prefix.len or key[@import("manifest.zig").internal_manifest_prefix.len] == '/')) return error.ReservedKey;
                const owned = try a.dupe(u8, key);
                errdefer a.free(owned);
                try rows.append(a, owned);
            },
            else => return error.UnsupportedFileType,
        }
    }
}

pub fn freeInventory(a: std.mem.Allocator, keys: [][]const u8) void {
    for (keys) |key| a.free(key);
    a.free(keys);
}

fn stageFile(io: std.Io, source: []const u8, destination: []const u8, budget: u64, digest: *[32]u8) !u64 {
    const cwd = std.Io.Dir.cwd();
    const input = try cwd.openFile(io, source, .{ .allow_directory = false, .follow_symlinks = false });
    defer input.close(io);
    const size = (try input.stat(io)).size;
    if (size > budget) return error.CaptureTooLarge;
    const output = try cwd.createFile(io, destination, .{ .exclusive = true });
    errdefer cwd.deleteFile(io, destination) catch {};
    defer output.close(io);
    var buf: [65536]u8 = undefined;
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    var offset: u64 = 0;
    while (offset < size) {
        const count: usize = @intCast(@min(size - offset, buf.len));
        if (try input.readPositionalAll(io, buf[0..count], offset) != count) return error.SourceChanged;
        hash.update(buf[0..count]);
        try output.writePositionalAll(io, buf[0..count], offset);
        offset += count;
    }
    if ((try input.stat(io)).size != size) return error.SourceChanged;
    try output.sync(io);
    digest.* = hash.finalResult();
    return size;
}

pub fn captureQuiescent(a: std.mem.Allocator, io: std.Io, rt: *runtime.Runtime, name: []const u8, root: []const u8, staging: []const u8) !@import("kokob").ids.SnapshotId {
    return captureQuiescentWithBase(a, io, rt, name, root, staging, null);
}

pub fn captureQuiescentProfiled(a: std.mem.Allocator, io: std.Io, rt: *runtime.Runtime, name: []const u8, root: []const u8, staging: []const u8, profile: *CaptureProfile) !@import("kokob").ids.SnapshotId {
    return captureQuiescentWithBaseProfile(a, io, rt, name, root, staging, null, profile);
}

/// Captures a quiescent tree while reusing verified revisions from an
/// existing manifest when the source digest is unchanged. The base manifest
/// is only an optimization: every reused revision is still verified by the
/// normal checkpoint publication path, and WAL remains authoritative.
pub fn captureQuiescentWithBase(
    a: std.mem.Allocator,
    io: std.Io,
    rt: *runtime.Runtime,
    name: []const u8,
    root: []const u8,
    staging: []const u8,
    base: ?@import("manifest.zig").Manifest,
) !@import("kokob").ids.SnapshotId {
    return captureQuiescentWithBaseProfile(a, io, rt, name, root, staging, base, null);
}

pub fn captureQuiescentWithBaseProfile(
    a: std.mem.Allocator,
    io: std.Io,
    rt: *runtime.Runtime,
    name: []const u8,
    root: []const u8,
    staging: []const u8,
    base: ?@import("manifest.zig").Manifest,
    profile: ?*CaptureProfile,
) !@import("kokob").ids.SnapshotId {
    const inventory_start = std.Io.Clock.awake.now(io);
    const keys = try inventory(a, io, root);
    defer freeInventory(a, keys);
    if (profile) |p| {
        addElapsed(io, &p.inventory_ns, inventory_start);
        p.source_files = keys.len;
    }
    const entries = try a.alloc(@import("manifest.zig").Entry, keys.len);
    defer a.free(entries);
    const digests = try a.alloc([64]u8, keys.len);
    defer a.free(digests);
    const revisions = try a.alloc([32]u8, keys.len);
    defer a.free(revisions);
    const changed_files = try a.alloc(runtime.Runtime.BatchFile, keys.len);
    defer a.free(changed_files);
    const changed_indices = try a.alloc(usize, keys.len);
    defer a.free(changed_indices);
    const stage_paths = try a.alloc([]u8, keys.len);
    var stage_path_count: usize = 0;
    defer {
        for (stage_paths[0..stage_path_count]) |staged| {
            std.Io.Dir.cwd().deleteFile(io, staged) catch {};
            a.free(staged);
        }
        a.free(stage_paths);
    }
    var changed_count: usize = 0;
    var budget = max_bytes;
    for (keys, 0..) |key, i| {
        const path = try std.fs.path.join(a, &.{ root, key });
        defer a.free(path);
        const source_hash_start = std.Io.Clock.awake.now(io);
        digests[i] = std.fmt.bytesToHex(try hashFile(io, path), .lower);
        if (profile) |p| addElapsed(io, &p.source_hash_ns, source_hash_start);
        var reused = false;
        if (base) |base_manifest| {
            var lo: usize = 0;
            var hi: usize = base_manifest.entries.len;
            while (lo < hi) {
                const mid = lo + (hi - lo) / 2;
                const order = std.mem.order(u8, base_manifest.entries[mid].key, key);
                if (order == .lt) lo = mid + 1 else hi = mid;
            }
            if (lo < base_manifest.entries.len and std.mem.eql(u8, base_manifest.entries[lo].key, key) and
                std.mem.eql(u8, base_manifest.entries[lo].sha256, &digests[i])) {
                std.mem.copyForwards(u8, revisions[i][0..], base_manifest.entries[lo].revision);
                entries[i] = .{ .key = key, .revision = &revisions[i], .sha256 = &digests[i] };
                reused = true;
                if (profile) |p| p.reused_revisions += 1;
            }
        }
        if (reused) continue;
        const staged = try std.fmt.allocPrint(a, "{s}/{d}.stage", .{ staging, i });
        stage_paths[stage_path_count] = staged;
        stage_path_count += 1;
        var staged_digest: [32]u8 = undefined;
        const stage_start = std.Io.Clock.awake.now(io);
        budget -= try stageFile(io, path, staged, budget, &staged_digest);
        if (profile) |p| addElapsed(io, &p.stage_ns, stage_start);
        const staged_hex = std.fmt.bytesToHex(staged_digest, .lower);
        if (!std.mem.eql(u8, &staged_hex, &digests[i])) return error.SourceChanged;
        changed_files[changed_count] = .{ .key = key, .path = staged };
        changed_indices[changed_count] = i;
        changed_count += 1;
    }

    if (profile) |p| p.new_revisions = changed_count;
    var batch_offset: usize = 0;
    while (batch_offset < changed_count) {
        const batch_end = @min(batch_offset + @import("kokob").max_revision_batch, changed_count);
        const capture_start = std.Io.Clock.awake.now(io);
        const ids = try rt.captureBatch(a, changed_files[batch_offset..batch_end]);
        if (profile) |p| addElapsed(io, &p.capture_ns, capture_start);
        for (ids, 0..) |id, j| {
            const index = changed_indices[batch_offset + j];
            revisions[index] = std.fmt.bytesToHex(id.bytes, .lower);
        }
        rt.store.freeHistory(ids);
        batch_offset = batch_end;
    }

    for (changed_indices[0..changed_count]) |i| {
        const key = keys[i];
        const verify_start = std.Io.Clock.awake.now(io);
        try rt.verifyRevision(a, key, &revisions[i], &digests[i]);
        if (profile) |p| addElapsed(io, &p.verify_ns, verify_start);
        entries[i] = .{ .key = key, .revision = &revisions[i], .sha256 = &digests[i] };
    }
    const final_inventory_start = std.Io.Clock.awake.now(io);
    const final = try inventory(a, io, root);
    defer freeInventory(a, final);
    if (profile) |p| addElapsed(io, &p.final_inventory_ns, final_inventory_start);
    if (final.len != keys.len) return error.SourceChanged;
    for (final, keys, 0..) |key, original, i| {
        if (!std.mem.eql(u8, key, original)) return error.SourceChanged;
        const path = try std.fs.path.join(a, &.{ root, key });
        defer a.free(path);
        const final_hash_start = std.Io.Clock.awake.now(io);
        const hex = std.fmt.bytesToHex(try hashFile(io, path), .lower);
        if (profile) |p| p.final_hash_ns += @intCast(final_hash_start.durationTo(std.Io.Clock.awake.now(io)).nanoseconds);
        if (!std.mem.eql(u8, &hex, &digests[i])) return error.SourceChanged;
    }
    const publish_start = std.Io.Clock.awake.now(io);
    const result = try @import("checkpoint.zig").publish(a, rt, name, .{ .entries = entries });
    if (profile) |p| addElapsed(io, &p.publish_ns, publish_start);
    return result;
}

fn containsPath(parent: []const u8, child: []const u8) bool {
    if (child.len < parent.len) return false;
    for (parent, 0..) |c, i| {
        const other = child[i];
        const equal = if (comptime @import("builtin").os.tag == .windows)
            (std.ascii.toLower(c) == std.ascii.toLower(other) or (c == '/' and other == '\\') or (c == '\\' and other == '/'))
        else c == other;
        if (!equal) return false;
    }
    if (child.len == parent.len) return true;
    return child[parent.len] == '/' or child[parent.len] == '\\';
}

/// Lexical guard for trusted canonical absolute paths. File enumeration and
/// staging separately refuse symlink traversal; callers must resolve aliases
/// and exclude symlink ancestors before invoking a mutating workflow.
pub fn validateLayout(store: []const u8, source: []const u8, stage: []const u8) !void {
    const paths = [_][]const u8{ store, source, stage };
    for (paths, 0..) |path, i| {
        if (!std.fs.path.isAbsolute(path)) return error.InvalidRoot;
        for (path) |c| if (c == 0) return error.InvalidRoot;
        for (paths[0..i]) |other| {
            if (containsPath(path, other) or containsPath(other, path)) return error.OverlappingRoots;
        }
    }
}

test "layout rejects nested roots but accepts siblings" {
    try validateLayout("/store", "/source", "/stage");
    try std.testing.expectError(error.OverlappingRoots, validateLayout("/source/store", "/source", "/stage"));
}

test "layout accepts native absolute separators" {
    if (comptime @import("builtin").os.tag == .windows) {
        try validateLayout("C:\\store", "C:\\source", "C:\\stage");
        try std.testing.expectError(error.OverlappingRoots, validateLayout("C:\\source\\store", "C:\\source", "C:\\stage"));
    }
}

test "native checkpoint base reuse and fresh restore parity" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer a.free(root);
    const workspace = try std.fmt.allocPrint(a, "{s}/workspace", .{root});
    defer a.free(workspace);
    const stage = try std.fmt.allocPrint(a, "{s}/stage", .{root});
    defer a.free(stage);
    const store_path = try std.fmt.allocPrint(a, "{s}/store", .{root});
    defer a.free(store_path);
    const restored = try std.fmt.allocPrint(a, "{s}/restored", .{root});
    defer a.free(restored);
    try std.Io.Dir.cwd().createDirPath(std.testing.io, workspace);
    try std.Io.Dir.cwd().createDirPath(std.testing.io, stage);
    const source = try std.fmt.allocPrint(a, "{s}/state.txt", .{workspace});
    defer a.free(source);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = source, .data = "before" });

    var rt = try runtime.Runtime.open(a, std.testing.io, store_path);
    defer rt.close();
    const before_id = try captureQuiescent(a, std.testing.io, &rt, "before", workspace, stage);
    const before_metadata = try rt.store.getSnapshotMetadata(before_id);
    defer rt.store.freeBytes(before_metadata);
    try std.testing.expect(before_metadata.len < 1024);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = source, .data = "after" });
    const before = try loader.load(a, &rt, "before");
    defer before.deinit();
    _ = try captureQuiescentWithBase(a, std.testing.io, &rt, "after", workspace, stage, before.value);
    const after = try loader.load(a, &rt, "after");
    defer after.deinit();
    const changes = try @import("diff.zig").compare(a, before.value, after.value);
    defer a.free(changes);
    try std.testing.expectEqual(@as(usize, 1), changes.len);
    try std.testing.expectEqual(@import("diff.zig").Kind.modified, changes[0].kind);
    try restoreFresh(a, std.testing.io, &rt, "before", restored);
    const restored_source = try std.fmt.allocPrint(a, "{s}/state.txt", .{restored});
    defer a.free(restored_source);
    const restored_bytes = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, restored_source, a, .limited(64));
    defer a.free(restored_bytes);
    try std.testing.expectEqualStrings("before", restored_bytes);
}
