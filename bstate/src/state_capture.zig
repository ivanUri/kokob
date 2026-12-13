const std = @import("std");
const runtime = @import("runtime.zig");
const manifest = @import("manifest.zig");
const checkpoint = @import("checkpoint.zig");
const kokob = @import("kokob");

pub const Source = struct { key: []const u8, staged_path: []const u8, sha256: []const u8 };

/// Input paths must refer to immutable, private staging files. Enumeration
/// and consistent staging are adapter responsibilities, not implied here.
pub fn capture(a: std.mem.Allocator, rt: *runtime.Runtime, name: []const u8, sources: []const Source) !kokob.ids.SnapshotId {
    if (sources.len > manifest.max_entries) return error.TooManyEntries;
    var prev: ?[]const u8 = null;
    for (sources) |source| {
        try runtime.validateKey(source.key);
        if (prev) |p| if (std.mem.order(u8, p, source.key) != .lt) return error.UnsortedOrDuplicateKey;
        prev = source.key;
        if (source.sha256.len != 64) return error.InvalidIdentity;
        _ = try kokob.ids.BlobId.fromHex(source.sha256);
    }
    const entries = try a.alloc(manifest.Entry, sources.len);
    defer a.free(entries);
    const ids = try a.alloc([32]u8, sources.len);
    defer a.free(ids);
    for (sources, entries, ids) |source, *entry, *hex| {
        const id = try rt.capture(source.key, source.staged_path);
        hex.* = std.fmt.bytesToHex(id.bytes, .lower);
        try rt.verifyRevision(a, source.key, hex, source.sha256);
        entry.* = .{ .key = source.key, .revision = hex, .sha256 = source.sha256 };
    }
    return checkpoint.publish(a, rt, name, .{ .entries = entries });
}
