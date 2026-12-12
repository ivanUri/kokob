const std = @import("std");
const kokob = @import("kokob");

pub const dispatcher = @import("dispatcher.zig");
pub const Mutation = dispatcher.Kind;
pub const Phase = dispatcher.Phase;

test { _ = dispatcher; }

pub const Runtime = struct {
    store: kokob.Store,
    namespace: kokob.ids.NamespaceId,

    pub fn open(a: std.mem.Allocator, io: std.Io, path: []const u8) !Runtime {
        var store = try kokob.Store.open(a, io, path, .{});
        errdefer store.close();
        const ns = try store.namespace("bstate");
        return .{ .store = store, .namespace = ns };
    }

    pub fn close(self: *Runtime) void {
        self.store.close();
    }

    // Caller must serialize operations and supply a verified, immutable staging file.
    // This publishes a revision only; it does not authorize a backing mutation.
    pub fn capture(self: *Runtime, key: []const u8, staged: []const u8) !kokob.ids.RevisionId {
        try validateKey(key);
        const hash = std.crypto.hash.sha2.Sha256;
        var digest: [hash.digest_length]u8 = undefined;
        hash.hash(key, &digest, .{});
        const hex = std.fmt.bytesToHex(digest, .lower);
        var object: [69]u8 = undefined;
        @memcpy(object[0..5], "file-");
        @memcpy(object[5..], &hex);
        return self.store.putRevision(self.namespace, &object, staged, "", true);
    }
};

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
