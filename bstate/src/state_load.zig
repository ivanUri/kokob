const std = @import("std");
const kokob = @import("kokob");
const runtime = @import("runtime.zig");
const manifest = @import("manifest.zig");

fn loadMembers(a: std.mem.Allocator, rt: *runtime.Runtime, id: kokob.ids.SnapshotId) ![]kokob.Item {
    var all: std.ArrayList(kokob.Item) = .empty;
    errdefer all.deinit(a);
    var cursor: ?kokob.query.Cursor = null;
    while (true) {
        var page = try rt.store.snapshotMembers(id, .{ .limit = kokob.query.max_page_size, .cursor = cursor });
        defer page.deinit(a);
        if (all.items.len + page.items.len > manifest.max_entries + 1) return error.SnapshotLimit;
        try all.appendSlice(a, page.items);
        if (page.next) |next| cursor = next else break;
    }
    return all.toOwnedSlice(a);
}

fn itemLess(_: void, lhs: kokob.Item, rhs: kokob.Item) bool {
    return std.mem.order(u8, &lhs.object.bytes, &rhs.object.bytes) == .lt;
}

pub fn load(a: std.mem.Allocator, rt: *runtime.Runtime, name: []const u8) !std.json.Parsed(manifest.Manifest) {
    const id = kokob.Store.snapshotId(rt.namespace, name);
    const bytes = try rt.store.getSnapshotMetadata(id);
    defer rt.store.freeBytes(bytes);
    if (bytes.len > kokob.max_metadata_bytes) return error.ManifestTooLarge;

    var value = try std.json.parseFromSlice(std.json.Value, a, bytes, .{ .allocate = .alloc_always });
    defer value.deinit();
    var pointer_mode = false;
    if (value.value == .object) if (value.value.object.get("format")) |format| {
        if (format == .string and std.mem.eql(u8, format.string, "bstate-manifest")) pointer_mode = true;
    };

    var parsed: std.json.Parsed(manifest.Manifest) = undefined;
    var pointer: ?std.json.Parsed(manifest.Pointer) = null;
    defer if (pointer) |p| p.deinit();
    if (pointer_mode) {
        pointer = try std.json.parseFromSlice(manifest.Pointer, a, bytes, .{ .allocate = .alloc_always });
        try pointer.?.value.validate();
        const manifest_key = try runtime.Runtime.manifestKey(a, name);
        defer a.free(manifest_key);
        const manifest_bytes = try rt.readRevision(a, pointer.?.value.manifest_revision, pointer.?.value.manifest_sha256, manifest_key, manifest.max_manifest_bytes);
        defer rt.store.freeBytes(manifest_bytes);
        var actual_digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(manifest_bytes, &actual_digest, .{});
        const actual_hex = std.fmt.bytesToHex(actual_digest, .lower);
        if (!std.mem.eql(u8, &actual_hex, pointer.?.value.manifest_sha256)) return error.ManifestDigestMismatch;
        parsed = try std.json.parseFromSlice(manifest.Manifest, a, manifest_bytes, .{ .allocate = .alloc_always });
    } else {
        parsed = try std.json.parseFromSlice(manifest.Manifest, a, bytes, .{ .allocate = .alloc_always });
    }
    errdefer parsed.deinit();
    try parsed.value.validate();
    if (pointer) |p| if (p.value.entry_count != parsed.value.entries.len) return error.ManifestCountMismatch;

    const members = try loadMembers(a, rt, id);
    defer a.free(members);
    const expected_count: usize = parsed.value.entries.len + if (pointer != null) @as(usize, 1) else 0;
    if (members.len != expected_count) return error.MembershipMismatch;

    const expected = try a.alloc(kokob.Item, expected_count);
    defer a.free(expected);
    for (parsed.value.entries, expected[0..parsed.value.entries.len]) |entry, *item| {
        try rt.verifyRevision(a, entry.key, entry.revision, entry.sha256);
        var rid: kokob.ids.RevisionId = undefined;
        _ = try std.fmt.hexToBytes(&rid.bytes, entry.revision);
        var rev = try rt.store.getRevision(rid);
        defer rev.deinit(a);
        item.* = .{ .object = rev.object, .revision = rid };
    }
    if (pointer) |p| {
        var rid: kokob.ids.RevisionId = undefined;
        _ = try std.fmt.hexToBytes(&rid.bytes, p.value.manifest_revision);
        const key = try runtime.Runtime.manifestKey(a, name);
        defer a.free(key);
        var rev = try rt.store.getRevision(rid);
        defer rev.deinit(a);
        expected[parsed.value.entries.len] = .{ .object = rev.object, .revision = rid };
        try rt.verifyRevision(a, key, p.value.manifest_revision, p.value.manifest_sha256);
    }
    std.mem.sort(kokob.Item, expected, {}, itemLess);
    std.mem.sort(kokob.Item, members, {}, itemLess);
    for (expected, members) |want, got| if (!std.meta.eql(want, got)) return error.MembershipMismatch;
    return parsed;
}
