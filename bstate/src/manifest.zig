const std = @import("std");
const runtime = @import("runtime.zig");

pub const Entry = struct {
    key: []const u8,
    revision: []const u8,
    sha256: []const u8,
};
pub const Manifest = struct {
    version: u32 = 1,
    entries: []const Entry,

    pub fn validate(self: Manifest) !void {
        if (self.version != 1 or self.entries.len > 500) return error.InvalidManifest;
        var previous: ?[]const u8 = null;
        for (self.entries) |entry| {
            try runtime.validateKey(entry.key);
            if (previous) |p| if (std.mem.order(u8, p, entry.key) != .lt) return error.UnsortedOrDuplicateKey;
            var components = std.mem.splitScalar(u8, entry.key, '/');
            var prefix_len: usize = 0;
            while (components.next()) |part| {
                prefix_len += part.len;
                if (prefix_len == entry.key.len) break;
                for (self.entries) |candidate| {
                    if (std.mem.eql(u8, candidate.key, entry.key[0..prefix_len])) return error.PathConflict;
                }
                prefix_len += 1;
            }
            previous = entry.key;
            var revision: [16]u8 = undefined;
            var digest: [32]u8 = undefined;
            if (entry.revision.len != 32 or entry.sha256.len != 64) return error.InvalidIdentity;
            _ = try std.fmt.hexToBytes(&revision, entry.revision);
            _ = try std.fmt.hexToBytes(&digest, entry.sha256);
        }
    }
};

test "manifest rejects duplicate keys" {
    const e: Entry = .{ .key = "a", .revision = "00000000000000000000000000000000", .sha256 = "0000000000000000000000000000000000000000000000000000000000000000" };
    try std.testing.expectError(error.UnsortedOrDuplicateKey, (Manifest{ .entries = &.{e,e} }).validate());
}

test "manifest rejects file ancestor" {
    const revision = "00000000000000000000000000000000";
    const digest = "0000000000000000000000000000000000000000000000000000000000000000";
    const entries = [_]Entry{
        .{ .key = "a", .revision = revision, .sha256 = digest },
        .{ .key = "a/b", .revision = revision, .sha256 = digest },
    };
    try std.testing.expectError(error.PathConflict, (Manifest{ .entries = &entries }).validate());
}
