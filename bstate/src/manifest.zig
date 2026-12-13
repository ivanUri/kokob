const std = @import("std");
const runtime = @import("runtime.zig");

pub const Entry = struct {
    key: []const u8,
    revision: []const u8,
    sha256: []const u8,
};
// A snapshot reserves one membership item for the durable manifest revision.
// This is bounded by the core snapshot item limit and keeps allocation and
// parsing costs explicit even for hostile metadata.
pub const max_entries: usize = 65535;
pub const max_manifest_bytes: u64 = 64 * 1024 * 1024;
pub const internal_manifest_prefix = ".__bstate_manifest__";

pub const Pointer = struct {
    format: []const u8,
    version: u32,
    manifest_revision: []const u8,
    manifest_sha256: []const u8,
    entry_count: usize,

    pub fn validate(self: Pointer) !void {
        if (!std.mem.eql(u8, self.format, "bstate-manifest") or self.version != 2 or self.entry_count > max_entries) return error.InvalidManifestPointer;
        if (self.manifest_revision.len != 32 or self.manifest_sha256.len != 64) return error.InvalidManifestPointer;
        var revision: [16]u8 = undefined;
        var digest: [32]u8 = undefined;
        _ = std.fmt.hexToBytes(&revision, self.manifest_revision) catch return error.InvalidManifestPointer;
        _ = std.fmt.hexToBytes(&digest, self.manifest_sha256) catch return error.InvalidManifestPointer;
    }
};

pub const Manifest = struct {
    version: u32 = 1,
    entries: []const Entry,

    pub fn validate(self: Manifest) !void {
        if (self.version != 1 or self.entries.len > max_entries) return error.InvalidManifest;
        var previous: ?[]const u8 = null;
        for (self.entries) |entry| {
            try runtime.validateKey(entry.key);
            if (std.mem.startsWith(u8, entry.key, internal_manifest_prefix) and
                (entry.key.len == internal_manifest_prefix.len or entry.key[internal_manifest_prefix.len] == '/')) return error.ReservedKey;
            if (previous) |p| if (std.mem.order(u8, p, entry.key) != .lt) return error.UnsortedOrDuplicateKey;
            // Entries are sorted. Check each possible file ancestor with a
            // binary search; this is O(N log N) overall for bounded depth,
            // rather than the former O(N²) full-entry scan.
            var components = std.mem.splitScalar(u8, entry.key, '/');
            var prefix_len: usize = 0;
            while (components.next()) |part| {
                prefix_len += part.len;
                if (prefix_len < entry.key.len) {
                    var lo: usize = 0;
                    var hi: usize = self.entries.len;
                    while (lo < hi) {
                        const mid = lo + (hi - lo) / 2;
                        const order = std.mem.order(u8, self.entries[mid].key, entry.key[0..prefix_len]);
                        if (order == .lt) lo = mid + 1 else hi = mid;
                    }
                    if (lo < self.entries.len and std.mem.eql(u8, self.entries[lo].key, entry.key[0..prefix_len])) return error.PathConflict;
                    prefix_len += 1;
                }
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

test "manifest pointer is bounded and validates identities" {
    const pointer: Pointer = .{
        .format = "bstate-manifest",
        .version = 2,
        .manifest_revision = "00000000000000000000000000000000",
        .manifest_sha256 = "0000000000000000000000000000000000000000000000000000000000000000",
        .entry_count = 65535,
    };
    try pointer.validate();
    var bad = pointer;
    bad.entry_count += 1;
    try std.testing.expectError(error.InvalidManifestPointer, bad.validate());
}
