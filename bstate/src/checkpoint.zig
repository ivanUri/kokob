const std = @import("std");
const kokob = @import("kokob");
const runtime = @import("runtime.zig");
const manifest = @import("manifest.zig");

/// Publishes explicit membership only; caller supplies a consistent captured state.
/// No implicit inclusion of unrelated heads or deleted keys.
pub fn publish(a: std.mem.Allocator, rt: *runtime.Runtime, name: []const u8, state: manifest.Manifest) !kokob.ids.SnapshotId {
    try state.validate();
    const items = try a.alloc(kokob.Item, state.entries.len);
    defer a.free(items);
    for (state.entries, items) |entry, *item| {
        try rt.verifyRevision(a, entry.key, entry.revision, entry.sha256);
        var id: kokob.ids.RevisionId = undefined;
        _ = try std.fmt.hexToBytes(&id.bytes, entry.revision);
        var rev = try rt.store.getRevision(id);
        defer rev.deinit(a);
        item.* = .{ .object = rev.object, .revision = id };
    }
    const metadata = try std.json.Stringify.valueAlloc(a, state, .{});
    defer a.free(metadata);
    if (metadata.len > kokob.max_metadata_bytes) return error.ManifestTooLarge;
    return rt.store.snapshot(rt.namespace, name, items, metadata);
}
