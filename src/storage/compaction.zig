const std = @import("std");
const pack = @import("pack.zig");
const ChunkStore = @import("chunk_store.zig").Store;
const ContentStore = @import("content_store.zig").Store;
const ids = @import("../core/ids.zig");
pub const Live = std.AutoHashMap([32]u8, void);

/// All surviving manifests, including orphan manifests not yet swept, are
/// roots for physical chunk compaction. The caller holds the Engine lock.
pub fn mark(a: std.mem.Allocator, io: std.Io, root: []const u8, store: *ContentStore) !Live {
    var live = Live.init(a);
    errdefer live.deinit();
    const folder = try a.print("{s}/manifests", .{root});
    defer a.free(folder);
    var dir = std.Io.Dir.cwd().openDir(io, folder, .{ .iterate = true, .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return live,
        else => return err,
    };
    defer dir.close(io);
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .file or entry.name.len != 69 or !std.mem.endsWith(u8, entry.name, ".kobm")) continue;
        const id = try ids.BlobId.fromHex(entry.name[0..64]);
        const manifest = try store.readManifest(id.sha256);
        defer a.free(manifest.entries);
        for (manifest.entries) |item| {
            if (store.chunks.index.find(item.digest) == null) return error.MissingChunk;
            try live.put(item.digest, {});
        }
    }
    return live;
}

/// Rebuild the same pack ordinal from its canonical live records. Keep the
/// first locator selected by the rebuilt index, never a later duplicate.
/// Atomic replacement of each pack independently preserves every live chunk
/// at every crash boundary, even when other packs have not yet been rewritten.
pub fn rewrite(a: std.mem.Allocator, store: *const ChunkStore, live: *const Live, pack_id: u64, bytes: []const u8) ![]u8 {
    const bounds = try pack.bounds(bytes);
    var body: std.ArrayList(u8) = .empty;
    defer body.deinit(a);
    try body.appendSlice(a, pack.seal_header);
    var offset = bounds.start;
    while (offset < bounds.end) {
        const header = try pack.parseHeader(bytes[offset..bounds.end]);
        const logical = try pack.decodeOwned(a, bytes[0..bounds.end], offset);
        defer a.free(logical);
        const end = offset + header.size + header.stored;
        if (live.contains(header.digest)) {
            const loc = store.index.find(header.digest) orelse return error.MissingChunk;
            if (loc.pack_id == pack_id and loc.offset == offset) try body.appendSlice(a, bytes[offset..end]);
        }
        offset = end;
    }
    if (offset != bounds.end) return error.InvalidPackInventory;
    if (body.items.len + pack.seal_size > @import("chunk_store.zig").max_pack_bytes) {
        // A legacy pack may already occupy the full limit and not fit the
        // new seal. Leave that pack unchanged rather than expanding the limit.
        return a.dupe(u8, bytes);
    }
    const footer = pack.seal(body.items);
    try body.appendSlice(a, &footer);
    return body.toOwnedSlice(a);
}

test "compaction retains canonical live chunk and drops dead bytes" {
    const a = std.testing.allocator;
    const first = try pack.encode(a, "live"); defer a.free(first);
    const dead = try pack.encode(a, "dead"); defer a.free(dead);
    const bytes = try std.mem.concat(a, u8, &.{ first, dead, first }); defer a.free(bytes);
    var store: ChunkStore = .{ .allocator = a, .io = std.testing.io, .root = "", .index = @import("content_index.zig").Index.init(a) };
    defer store.deinit();
    try store.index.scan(1, bytes);
    var live = Live.init(a); defer live.deinit();
    const h = try pack.parseHeader(first);
    try live.put(h.digest, {});
    const out = try rewrite(a, &store, &live, 1, bytes); defer a.free(out);
    const b = try pack.bounds(out);
    const decoded = try pack.decodeOwned(a, out[0..b.end], b.start); defer a.free(decoded);
    try std.testing.expectEqualStrings("live", decoded);
    try std.testing.expectEqual(b.end, b.start + first.len);
}

/// Read-only estimate for repacking canonical live records in ordinal order.
/// Does not authorize retirement: current inventory requires contiguous IDs.
pub const ConsolidationEstimate = struct {
    current_packs: u64 = 0,
    target_packs: u64 = 0,
    current_bytes: u64 = 0,
    target_bytes: u64 = 0,
    live_records: u64 = 0,
    temporary_bytes_upper_bound: u64 = 0,
};
pub fn estimate(store: *ChunkStore, live: *const Live) !ConsolidationEstimate {
    var out: ConsolidationEstimate = .{};
    var used: usize = 0;
    const overhead = pack.seal_header.len + pack.seal_size;
    const limit = @import("chunk_store.zig").max_pack_bytes;
    var id: u64 = 1;
    while (id < store.next_id) : (id += 1) {
        const path = try store.path(.{ .number = id }); defer store.allocator.free(path);
        const bytes = try store.readPack(path); defer store.allocator.free(bytes);
        out.current_packs += 1;
        out.current_bytes += bytes.len;
        const b = try pack.bounds(bytes);
        var offset = b.start;
        while (offset < b.end) {
            const h = try pack.parseHeader(bytes[offset..b.end]);
            const logical = try pack.decodeOwned(store.allocator, bytes[0..b.end], offset); defer store.allocator.free(logical);
            const n = h.size + @as(usize, h.stored);
            if (n > b.end-offset) return error.InvalidPackInventory;
            if (live.contains(h.digest)) {
                const loc = store.index.find(h.digest) orelse return error.MissingChunk;
                if (loc.pack_id == id and loc.offset == offset) {
                    if (n + overhead > limit) return error.InvalidChunkLength;
                    if (used == 0 or used+n > limit) {
                        out.target_packs += 1;
                        out.target_bytes += overhead;
                        used = overhead;
                    }
                    used += n;
                    out.target_bytes += n;
                    out.live_records += 1;
                }
            }
            offset += n;
        }
        if (offset != b.end) return error.InvalidPackInventory;
    }
    if (out.live_records != live.count()) return error.MissingChunk;
    out.temporary_bytes_upper_bound = out.target_bytes;
    return out;
}
