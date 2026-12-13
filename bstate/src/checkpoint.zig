const std = @import("std");
const kokob = @import("kokob");
const runtime = @import("runtime.zig");
const manifest = @import("manifest.zig");

fn sha256(bytes: []const u8) [32]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return digest;
}

/// Publishes explicit membership only. The complete manifest is itself a
/// content-addressed revision; snapshot metadata contains only a bounded
/// descriptor, so metadata size no longer scales with workspace size.
pub fn publish(a: std.mem.Allocator, rt: *runtime.Runtime, name: []const u8, state: manifest.Manifest) !kokob.ids.SnapshotId {
    try state.validate();
    const encoded = try std.json.Stringify.valueAlloc(a, state, .{});
    defer a.free(encoded);
    if (encoded.len > manifest.max_manifest_bytes) return error.ManifestTooLarge;

    const manifest_digest = sha256(encoded);
    const manifest_key = try runtime.Runtime.manifestKey(a, name);
    defer a.free(manifest_key);
    const manifest_revision_id = try rt.captureBytes(manifest_key, encoded);
    const manifest_revision = std.fmt.bytesToHex(manifest_revision_id.bytes, .lower);
    const manifest_sha256 = std.fmt.bytesToHex(manifest_digest, .lower);

    const items = try a.alloc(kokob.Item, state.entries.len + 1);
    defer a.free(items);
    for (state.entries, items[0..state.entries.len]) |entry, *item| {
        try rt.verifyRevision(a, entry.key, entry.revision, entry.sha256);
        var id: kokob.ids.RevisionId = undefined;
        _ = try std.fmt.hexToBytes(&id.bytes, entry.revision);
        var rev = try rt.store.getRevision(id);
        defer rev.deinit(a);
        item.* = .{ .object = rev.object, .revision = id };
    }
    var manifest_rev = try rt.store.getRevision(manifest_revision_id);
    defer manifest_rev.deinit(a);
    items[state.entries.len] = .{ .object = manifest_rev.object, .revision = manifest_revision_id };

    const pointer: manifest.Pointer = .{
        .format = "bstate-manifest",
        .version = 2,
        .manifest_revision = &manifest_revision,
        .manifest_sha256 = &manifest_sha256,
        .entry_count = state.entries.len,
    };
    try pointer.validate();
    const metadata = try std.json.Stringify.valueAlloc(a, pointer, .{});
    defer a.free(metadata);
    if (metadata.len > kokob.max_metadata_bytes) return error.ManifestTooLarge;
    return rt.store.snapshot(rt.namespace, name, items, metadata);
}
