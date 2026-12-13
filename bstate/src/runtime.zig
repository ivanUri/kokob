const std = @import("std");
const kokob = @import("kokob");

pub const dispatcher = @import("dispatcher.zig");
pub const Mutation = dispatcher.Kind;
pub const Phase = dispatcher.Phase;

test { _ = dispatcher; _ = @import("manifest.zig"); _ = @import("diff.zig"); }

pub const Runtime = struct {
    store: kokob.Store,
    namespace: kokob.ids.NamespaceId,

    pub fn open(a: std.mem.Allocator, io: std.Io, path: []const u8) !Runtime {
        var store = try kokob.Store.open(a, io, path, .{ .reuse_wal_handle = true });
        errdefer store.close();
        const ns = store.namespace("bstate") catch |err| switch (err) {
            error.NamespaceExists => kokob.Store.namespaceId("bstate"),
            else => return err,
        };
        return .{ .store = store, .namespace = ns };
    }

    pub fn openReadOnly(a: std.mem.Allocator, io: std.Io, path: []const u8) !Runtime {
        const store = try kokob.Store.openReadOnly(a, io, path, .{});
        return .{ .store = store, .namespace = kokob.Store.namespaceId("bstate") };
    }

    pub fn close(self: *Runtime) void {
        self.store.close();
    }

    // Caller must serialize operations and supply a verified, immutable staging file.
    // This publishes a revision only; it does not authorize a backing mutation.
    pub fn capture(self: *Runtime, key: []const u8, staged: []const u8) !kokob.ids.RevisionId {
        try validateKey(key);
        const object = objectKey(key);
        return self.store.putRevision(self.namespace, &object, staged, "", true);
    }

    pub const BatchFile = struct { key: []const u8, path: []const u8 };

    pub fn captureBatch(self: *Runtime, a: std.mem.Allocator, files: []const BatchFile) ![]kokob.ids.RevisionId {
        if (files.len == 0 or files.len > kokob.max_revision_batch) return error.InvalidBatchOperationCount;
        const native = try a.alloc(kokob.RevisionFile, files.len);
        defer a.free(native);
        const objects = try a.alloc([69]u8, files.len);
        defer a.free(objects);
        for (files, objects, native) |file, *object, *revision_file| {
            try validateKey(file.key);
            object.* = objectKey(file.key);
            revision_file.* = .{ .key = object, .path = file.path };
        }
        return self.store.putRevisionBatch(self.namespace, native, true);
    }

    pub fn captureBytes(self: *Runtime, key: []const u8, bytes: []const u8) !kokob.ids.RevisionId {
        try validateKey(key);
        const object = objectKey(key);
        return self.store.putRevisionBytes(self.namespace, &object, bytes, "");
    }

    pub fn manifestKey(a: std.mem.Allocator, name: []const u8) ![]u8 {
        try validateKey(name);
        return std.fmt.allocPrint(a, ".__bstate_manifest__/{s}", .{name});
    }

    pub fn readRevision(self: *Runtime, a: std.mem.Allocator, revision: []const u8, digest: []const u8, key: []const u8, limit: u64) ![]u8 {
        try self.verifyRevision(a, key, revision, digest);
        const blob = try kokob.ids.BlobId.fromHex(digest);
        return self.store.readBlobLimited(blob, limit);
    }

    pub fn history(self: *Runtime, key: []const u8) ![]kokob.ids.RevisionId {
        try validateKey(key);
        const object = objectKey(key);
        return self.store.revisionHistory(self.namespace, &object);
    }

    pub fn freeHistory(self: *Runtime, revisions: []kokob.ids.RevisionId) void {
        self.store.freeHistory(revisions);
    }

    pub fn head(self: *Runtime, key: []const u8) !kokob.query.Revision {
        try validateKey(key);
        const object = objectKey(key);
        return self.store.getHead(self.namespace, &object);
    }

    pub fn exportVerified(self: *Runtime, a: std.mem.Allocator, key: []const u8, revision: []const u8, digest: []const u8, output: []const u8) !void {
        try self.verifyRevision(a, key, revision, digest);
        var id: kokob.ids.RevisionId = undefined;
        _ = try std.fmt.hexToBytes(&id.bytes, revision);
        try self.store.exportRevision(id, output);
    }

    pub fn verifyRevision(self: *Runtime, a: std.mem.Allocator, key: []const u8, revision: []const u8, digest: []const u8) !void {
        try validateKey(key);
        if (revision.len != 32 or digest.len != 64) return error.InvalidIdentity;
        var id: kokob.ids.RevisionId = undefined;
        _ = try std.fmt.hexToBytes(&id.bytes, revision);
        var record = try self.store.getRevision(id);
        defer record.deinit(a);
        const object = objectKey(key);
        const expected = kokob.Store.objectId(self.namespace, &object);
        if (!std.mem.eql(u8, &record.object.bytes, &expected.bytes)) return error.RevisionObjectMismatch;
        const blob = try kokob.ids.BlobId.fromHex(digest);
        const actual = record.blob orelse return error.MissingBeforeImage;
        if (!std.mem.eql(u8, &actual.sha256, &blob.sha256)) return error.RevisionDigestMismatch;
    }
};

fn objectKey(key: []const u8) [69]u8 {
        const hash = std.crypto.hash.sha2.Sha256;
        var digest: [hash.digest_length]u8 = undefined;
        hash.hash(key, &digest, .{});
        const hex = std.fmt.bytesToHex(digest, .lower);
        var object: [69]u8 = undefined;
        @memcpy(object[0..5], "file-");
        @memcpy(object[5..], &hex);
        return object;
}

pub fn validateKey(key: []const u8) !void {
    if (key.len == 0 or key.len > 4096) return error.InvalidPath;
    var parts = std.mem.splitScalar(u8, key, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return error.InvalidPath;
        for (part) |c| {
            if (c == 0 or c == 92 or c == ':') return error.InvalidPath;
        }
    }
}

test "relative path contract" {
    try validateKey("src/main.zig");
    for ([_][]const u8{ "", "/root", "../file", "a//b", "a/./b", "a/../b", "C:foo" }) |key| {
        try std.testing.expectError(error.InvalidPath, validateKey(key));
    }
}

test {
    _ = @import("session_journal.zig");
    _ = @import("rollback_transaction.zig");
    _ = @import("rollback_reconcile.zig");
    _ = @import("rollback_journal.zig");
    _ = @import("rollback_executor.zig");
}
