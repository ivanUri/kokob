//! KokoB Zig SDK v0.1 candidate. One handle belongs to one caller/thread.
const std = @import("std");
const core = @import("engine.zig");
pub const ids = @import("core/ids.zig");
pub const Options = core.Options;
pub const RuntimeStats = core.RuntimeStats;
pub const BatchFile = core.BatchFile;
pub const RangeIntegrity = core.Engine.RangeIntegrity;
pub const IntegrityReport = core.Engine.IntegrityReport;
pub const Item = core.version_event.Item;
pub const Target = core.version_event.Target;
pub const Revision = core.version.Revision; // Legacy borrowed representation; prefer OwnedRevision.
pub const OwnedRevision = query.Revision;
pub const max_metadata_bytes = core.version_event.max_metadata;
pub const max_snapshot_items = core.version_event.max_snapshot_items;
pub const SnapshotDiff = core.version.SnapshotDiff;
pub const Diff = core.version.Diff;
pub const MaintenanceMode = @import("storage/maintenance.zig").Mode;
pub const MaintenancePlan = @import("storage/maintenance.zig").Plan;
pub const MaintenanceResult = @import("storage/maintenance.zig").Result;
pub const VersionCheckpointReport = core.version_checkpoint.Report;
pub const query = @import("sdk/query.zig");
pub const tree_manifest = @import("sdk/tree_manifest.zig");
pub const changes = @import("sdk/changes.zig");
pub const RevisionFile = struct { key: []const u8, path: []const u8, metadata: []const u8 = "" };
pub const RevisionExport = struct { id: ids.RevisionId, path: []const u8 };
pub const max_revision_batch = 4096;
pub const ChunkConfig = @import("storage/chunker.zig").Config;
pub const CompressionPolicy = @import("storage/compression.zig").Policy;
pub const sdk_version = "0.1.0";

/// Owns Engine and its lock. Close before moving to another owner; methods
/// must not be invoked concurrently on one handle. Independent readers can
/// coexist. Returned owned slices are freed via freeBytes/freeHistory.
pub const Store = struct {
    engine: core.Engine,
    pub fn open(a: std.mem.Allocator, io: std.Io, root: []const u8, options: Options) !Store {
        return .{ .engine = try core.Engine.openWithOptions(a, io, root, options) };
    }
    pub fn openReadOnly(a: std.mem.Allocator, io: std.Io, root: []const u8, options: Options) !Store {
        return .{ .engine = try core.Engine.openReadOnlyWithOptions(a, io, root, options) };
    }
    /// Checked close preserves the handle on WriterBusy.
    pub fn tryClose(self: *Store) !void {
        try self.engine.close();
        self.* = undefined;
    }
    /// Compatibility close: outstanding streaming handles must be closed first.
    pub fn close(self: *Store) void { self.engine.deinit(); self.* = undefined; }
    pub fn put(self: *Store, key: []const u8, path: []const u8, is_packed: bool) !void {
        if (is_packed) return self.engine.putChunkedFile(key, path, .{}, null);
        return self.engine.putFile(key, path);
    }
    pub fn putBatch(self: *Store, files: []const BatchFile, is_packed: bool) !void {
        try self.engine.putFiles(files, is_packed);
    }
    pub fn get(self: *Store, key: []const u8, output: []const u8) !void { try self.engine.getFile(key, output); }
    pub fn readRange(self: *Store, key: []const u8, offset: u64, len: usize, integrity: RangeIntegrity) ![]u8 {
        return self.engine.readKeyRange(key, offset, len, integrity);
    }
    pub fn readBlobRange(self: *Store, id: ids.BlobId, offset: u64, len: usize, integrity: RangeIntegrity) ![]u8 {
        return self.engine.readBlobRange(id, offset, len, integrity);
    }
    pub fn readBlob(self: *Store, id: ids.BlobId) ![]u8 { return self.engine.readBlob(id); }
    pub fn readBlobLimited(self: *Store, id: ids.BlobId, limit: u64) ![]u8 { return self.engine.readBlobLimited(id, limit); }
    pub fn freeBytes(self: *Store, bytes: []u8) void { self.engine.allocator.free(bytes); }
    pub fn checkpoint(self: *Store) !void { try self.engine.checkpointNow(); }
    pub fn createVersionCheckpoint(self: *Store) !VersionCheckpointReport { return self.engine.createVersionCheckpoint(); }
    pub fn inspectVersionCheckpoint(self: *Store) !VersionCheckpointReport { return self.engine.inspectVersionCheckpoint(); }
    pub fn stats(self: *const Store) RuntimeStats { return self.engine.stats; }
    pub fn cacheStats(self: *const Store) @import("storage/read_cache.zig").Stats { return self.engine.cacheStats(); }
    pub fn walIoStats(self: *const Store) core.Engine.WalIoStats { return self.engine.walIoStats(); }
    pub fn verify(self: *Store) !IntegrityReport { return self.engine.verifyInventory(); }
    pub fn namespace(self: *Store, name: []const u8) !ids.NamespaceId { return self.engine.createNamespace(name); }
    pub fn namespaceId(name: []const u8) ids.NamespaceId { return core.version_event.namespaceId(name); }
    pub fn snapshotId(ns: ids.NamespaceId, name: []const u8) ids.SnapshotId { return core.version_event.snapshotId(ns, name); }
    pub fn objectId(ns: ids.NamespaceId, name: []const u8) ids.ObjectId { return core.version_event.objectId(ns, name); }
    pub fn putRevision(self: *Store, ns: ids.NamespaceId, key: []const u8, path: []const u8, metadata: []const u8, is_packed: bool) !ids.RevisionId {
        return self.engine.putRevisionFile(ns, key, path, metadata, is_packed);
    }
    pub fn putRevisionBytes(self: *Store, ns: ids.NamespaceId, key: []const u8, bytes: []const u8, metadata: []const u8) !ids.RevisionId {
        return self.engine.putRevisionBytes(ns, key, bytes, metadata);
    }
    /// One atomic publication for distinct keys. Failed ingestion may leave orphan content.
    pub fn putRevisionBatch(self: *Store, ns: ids.NamespaceId, files: []const RevisionFile, is_packed: bool) ![]ids.RevisionId {
        return @import("storage/revision_batch.zig").put(&self.engine, ns, files, is_packed, .{}, null);
    }
    pub fn putPackedRevisionBatch(self: *Store, ns: ids.NamespaceId, files: []const RevisionFile, config: ChunkConfig, policy: ?CompressionPolicy) ![]ids.RevisionId {
        return @import("storage/revision_batch.zig").put(&self.engine, ns, files, true, config, policy);
    }
    /// Outputs are individually verified, not an atomic filesystem transaction.
    pub fn exportRevisionBatch(self: *Store, files: []const RevisionExport) !void {
        if (files.len == 0 or files.len > max_revision_batch) return error.InvalidBatchOperationCount;
        for (files) |file| try self.exportRevision(file.id, file.path);
    }
    pub fn deleteRevision(self: *Store, ns: ids.NamespaceId, key: []const u8, metadata: []const u8) !ids.RevisionId {
        return self.engine.deleteVersionObject(ns, key, metadata);
    }
    pub fn revisionHistory(self: *Store, ns: ids.NamespaceId, key: []const u8) ![]ids.RevisionId {
        return self.engine.versions.history(self.engine.allocator, core.version_event.objectId(ns, key));
    }
    pub fn freeHistory(self: *Store, values: []ids.RevisionId) void { self.engine.allocator.free(values); }
    pub fn exportRevision(self: *Store, id: ids.RevisionId, output: []const u8) !void { try self.engine.exportRevision(id, output); }
    pub fn exportHead(self: *Store, ns: ids.NamespaceId, key: []const u8, output: []const u8) !void { try self.engine.exportVersionHead(ns, key, output); }
    pub fn restoreRevision(self: *Store, ns: ids.NamespaceId, key: []const u8, id: ids.RevisionId) !ids.RevisionId {
        return self.engine.restoreRevision(ns, key, id);
    }
    pub fn snapshot(self: *Store, ns: ids.NamespaceId, name: []const u8, items: ?[]const Item, metadata: []const u8) !ids.SnapshotId {
        return self.engine.createVersionSnapshot(ns, name, items, metadata);
    }
    pub fn restore(self: *Store, id: ids.SnapshotId) !void { try self.engine.restoreVersionSnapshot(id); }
    pub fn tag(self: *Store, ns: ids.NamespaceId, name: []const u8, target: ?Target) !void {
        try self.engine.setVersionTag(ns, name, target);
    }
    pub fn diff(self: *const Store, before: ids.RevisionId, after: ids.RevisionId) !Diff { return self.engine.versions.diff(before, after); }
    pub fn diffSnapshots(self: *const Store, before: ids.SnapshotId, after: ids.SnapshotId) !SnapshotDiff { return self.engine.versions.diffSnapshots(before, after); }
    pub fn pin(self: *Store, id: ids.BlobId, retain: bool) !void { try self.engine.setBlobPin(id, retain); }
    pub fn estimatePackConsolidation(self: *Store) !@import("storage/compaction.zig").ConsolidationEstimate {
        try self.queryReady();
        const c = @import("storage/compaction.zig");
        const content = try self.engine.contentStore(false);
        var live = try c.mark(self.engine.allocator, self.engine.io, self.engine.root, content);
        defer live.deinit();
        return c.estimate(&content.chunks, &live);
    }
    pub fn planMaintenance(self: *Store, mode: MaintenanceMode) !MaintenancePlan {
        return @import("storage/maintenance.zig").plan(&self.engine, mode);
    }
    pub fn applyMaintenance(self: *Store, mode: MaintenanceMode, token: []const u8) !MaintenanceResult {
        return @import("storage/maintenance.zig").apply(&self.engine, mode, token);
    }
    pub fn repairCheckpoints(self: *Store) !void {
        try @import("storage/maintenance.zig").repairCheckpoints(&self.engine);
    }
    pub fn repairBlob(self: *Store, id: ids.BlobId, source: []const u8) !void {
        try @import("storage/maintenance.zig").repairBlob(&self.engine, id, source);
    }
    pub fn migrateBlob(self: *Store, id: ids.BlobId, retire: bool) !void {
        try @import("storage/maintenance.zig").migrateLoose(&self.engine, id, retire);
    }
    fn queryReady(self: *const Store) !void {
        if (self.engine.log.poisoned or self.engine.log.active_transaction) return error.WriterBusy;
    }
    pub fn listNamespaces(self:*const Store,req:query.Request)!query.Page(query.Namespace){try self.queryReady();return query.namespaces(&self.engine.versions,self.engine.allocator,req);}
    pub fn listObjects(self:*const Store,ns:ids.NamespaceId,req:query.Request)!query.Page(query.Object){try self.queryReady();return query.objects(&self.engine.versions,self.engine.allocator,ns,req);}
    pub fn listVersionSnapshots(self:*const Store,ns:ids.NamespaceId,req:query.Request)!query.Page(query.Snapshot){try self.queryReady();return query.snapshots(&self.engine.versions,self.engine.allocator,ns,req);}
    pub fn listTags(self:*const Store,ns:ids.NamespaceId,req:query.Request)!query.Page(query.Tag){try self.queryReady();return query.tags(&self.engine.versions,self.engine.allocator,ns,req);}
    pub fn snapshotMembers(self:*const Store,id:ids.SnapshotId,req:query.Request)!query.Page(Item){try self.queryReady();return query.members(&self.engine.versions,self.engine.allocator,id,req);}
    pub fn historyPage(self:*const Store,id:ids.ObjectId,req:query.HistoryRequest)!query.HistoryPage{try self.queryReady();return query.history(&self.engine.versions,self.engine.allocator,id,req);}
    pub fn getObject(self:*const Store,id:ids.ObjectId)!query.Object{try self.queryReady();return query.getObject(&self.engine.versions,id);}
    pub fn getVersionSnapshot(self:*const Store,id:ids.SnapshotId)!query.Snapshot{try self.queryReady();return query.getSnapshot(&self.engine.versions,id);}
    pub fn getRevision(self:*const Store,id:ids.RevisionId)!query.Revision{try self.queryReady();return query.revision(&self.engine.versions,self.engine.allocator,id);}
    pub fn getHead(self:*const Store,ns:ids.NamespaceId,name:[]const u8)!query.Revision{try self.queryReady();return query.head(&self.engine.versions,self.engine.allocator,ns,name);}
    pub fn getSnapshotMetadata(self:*const Store,id:ids.SnapshotId)![]u8{try self.queryReady();return query.snapshotMetadata(&self.engine.versions,self.engine.allocator,id);}
    pub fn resolveTag(self:*const Store,ns:ids.NamespaceId,name:[]const u8)!?Target{try self.queryReady();return self.engine.versions.resolveTag(ns,name);}
    pub fn detailedDiff(self:*const Store,before:ids.SnapshotId,after:ids.SnapshotId)![]changes.Change{try self.queryReady();return changes.compare(&self.engine.versions,self.engine.allocator,before,after);}
    pub fn previewRestore(self:*const Store,id:ids.SnapshotId)![]changes.Change{try self.queryReady();return changes.preview(&self.engine.versions,self.engine.allocator,id);}
    pub fn freeChanges(self:*const Store,rows:[]changes.Change)void{self.engine.allocator.free(rows);}
    pub fn exportBundle(self: *Store, path: []const u8) !void { try self.engine.exportVersionBundle(path); }
    pub fn importBundle(self: *Store, path: []const u8) !void { try self.engine.importVersionBundle(path); }
};

test "SDK batch writes, explicit checkpoint and independent readers" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{}); defer tmp.cleanup();
    const root = try a.print(".zig-cache/tmp/{s}/store", .{tmp.sub_path}); defer a.free(root);
    const input = try a.print(".zig-cache/tmp/{s}/input", .{tmp.sub_path}); defer a.free(input);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = input, .data = "sdk bytes" });
    {
        var store = try Store.open(a, std.testing.io, root, .{ .checkpoint_every_transactions = 0, .reuse_wal_handle = true });
        defer store.close();
        try store.putBatch(&.{ .{ .key = "a", .path = input }, .{ .key = "b", .path = input } }, true);
        try std.testing.expectEqual(@as(u64, 1), store.stats().commits);
        try std.testing.expectEqual(@as(u64, 1), store.stats().validation_reuses);
        try std.testing.expectEqual(@as(u64, 0), store.stats().checkpoint_attempts);
        try store.checkpoint();
        try std.testing.expectEqual(@as(u64, 1), store.stats().checkpoint_successes);
    }
    var first = try Store.openReadOnly(a, std.testing.io, root, .{ .read_cache_bytes = 4096 }); defer first.close();
    var second = try Store.openReadOnly(a, std.testing.io, root, .{ .nonblocking_lock = true }); defer second.close();
    const x = try first.readRange("a", 0, 3, .touched_chunks); defer first.freeBytes(x);
    const y = try first.readRange("a", 0, 3, .touched_chunks); defer first.freeBytes(y);
    const z = try second.readRange("b", 0, 3, .full_blob); defer second.freeBytes(z);
    try std.testing.expectEqualStrings("sdk", x);
    try std.testing.expectEqualSlices(u8, x, y);
    try std.testing.expectEqualSlices(u8, x, z);
    try std.testing.expect(first.cacheStats().hits > 0);
    try std.testing.expectError(error.ReadOnly, first.checkpoint());
}


test "SDK checked close preserves outstanding writer" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try a.print(".zig-cache/tmp/{s}/store", .{tmp.sub_path});
    defer a.free(root);
    var store = try Store.open(a, std.testing.io, root, .{});
    var opened = true;
    defer if (opened) store.close();
    {
        const content = try store.engine.contentStore(true);
        var writer = try content.beginWrite(.{});
        defer writer.deinit();
        try std.testing.expectError(error.WriterBusy, store.tryClose());
        try writer.write("sdk shutdown");
        _ = try writer.finish();
    }
    try store.tryClose();
    opened = false;
}

test "independent application semantics share content without sharing identity" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{}); defer tmp.cleanup();
    const root = try a.print(".zig-cache/tmp/{s}/store", .{tmp.sub_path}); defer a.free(root);
    const input = try a.print(".zig-cache/tmp/{s}/input", .{tmp.sub_path}); defer a.free(input);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = input, .data = "common payload" });
    const domains = [_][]const u8{"cad", "dataset", "backup"};
    const metadata = [_][]const u8{"approved", "epoch=120", "\x00\xff"};
    var revisions: [3]ids.RevisionId = undefined;
    {
        var store = try Store.open(a, std.testing.io, root, .{});
        defer store.close();
        for (domains, metadata, 0..) |domain, meta, i| {
            const ns = try store.namespace(domain);
            revisions[i] = try store.putRevision(ns, "item", input, meta, true);
            _ = try store.snapshot(ns, "baseline", null, meta);
        }
    }
    var store = try Store.openReadOnly(a, std.testing.io, root, .{});
    defer store.close();
    var first = try store.getRevision(revisions[0]); defer first.deinit(a);
    for (domains, metadata, revisions) |domain, meta, rid| {
        var rev = try store.getRevision(rid); defer rev.deinit(a);
        try std.testing.expectEqualSlices(u8, meta, rev.metadata);
        try std.testing.expectEqual(first.blob, rev.blob);
        try std.testing.expectEqual(Store.objectId(Store.namespaceId(domain), "item"), rev.object);
        const snap_meta = try store.getSnapshotMetadata(Store.snapshotId(Store.namespaceId(domain), "baseline"));
        defer store.freeBytes(snap_meta);
        try std.testing.expectEqualSlices(u8, meta, snap_meta);
    }
    try std.testing.expect(!std.meta.eql(revisions[0], revisions[1]));
}
