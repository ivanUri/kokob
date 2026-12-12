const std = @import("std");
const kokob = @import("kokob");
const runtime = @import("runtime.zig");
const manifest = @import("manifest.zig");

pub fn load(a: std.mem.Allocator, rt: *runtime.Runtime, name: []const u8) !std.json.Parsed(manifest.Manifest) {
    const id = kokob.Store.snapshotId(rt.namespace, name);
    const bytes = try rt.store.getSnapshotMetadata(id);
    defer rt.store.freeBytes(bytes);
    if (bytes.len > kokob.max_metadata_bytes) return error.ManifestTooLarge;
    const parsed = try std.json.parseFromSlice(manifest.Manifest, a, bytes, .{ .allocate = .alloc_always });
    errdefer parsed.deinit();
    try parsed.value.validate();
    var page = try rt.store.snapshotMembers(id, .{ .limit = 501 });
    defer page.deinit(a);
    if (page.next != null or page.items.len != parsed.value.entries.len) return error.MembershipMismatch;
    for (parsed.value.entries) |entry| {
        try rt.verifyRevision(a, entry.key, entry.revision, entry.sha256);
        var rid: kokob.ids.RevisionId = undefined;
        _ = try std.fmt.hexToBytes(&rid.bytes, entry.revision);
        var rev = try rt.store.getRevision(rid);
        defer rev.deinit(a);
        var found = false;
        for (page.items) |item| {
            if (std.meta.eql(item.object, rev.object) and std.meta.eql(item.revision, rid)) { found = true; break; }
        }
        if (!found) return error.MembershipMismatch;
    }
    return parsed;
}
