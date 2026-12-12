const std = @import("std");
const ids = @import("../core/ids.zig");
const ev = @import("version_event.zig");
const ingest = @import("revision_ingest.zig");

pub fn put(engine: anytype, ns: ids.NamespaceId, files: anytype, is_packed: bool, config: @import("chunker.zig").Config, policy: ?@import("compression.zig").Policy) ![]ids.RevisionId {
    try engine.requireVersionWriter();
    if (files.len == 0 or files.len > 4096) return error.InvalidBatchOperationCount;
    if (!engine.versions.namespaces.contains(ns.bytes)) return error.NamespaceNotFound;
    const a = engine.allocator;
    var keys = std.StringHashMap(void).init(a); defer keys.deinit();
    var budget: usize = 0;
    for (files) |file| {
        try ev.validName(file.key);
        try ev.validMetadata(file.metadata);
        if (keys.contains(file.key)) return error.DuplicateCatalogKey;
        try keys.put(file.key, {});
        budget += file.key.len + file.metadata.len + 256;
        if (budget > 60 * 1024 * 1024) return error.TransactionTooLarge;
    }
    const events = try a.alloc([]const u8, files.len); defer a.free(events);
    var count: usize = 0;
    defer for (events[0..count]) |event| a.free(event);
    const result = try a.alloc(ids.RevisionId, files.len); errdefer a.free(result);
    const blobs: ?[]ids.BlobId = if (is_packed) blk: {
        const paths = try a.alloc([]const u8, files.len); defer a.free(paths);
        for (files, 0..) |file, i| paths[i] = file.path;
        const store = try engine.contentStore(true);
        const before = store.ingested_logical_bytes;
        const packs = store.chunks.published_pack_bytes;
        const manifests = store.published_manifest_bytes;
        defer {
            engine.stats.packed_ingested_logical_bytes +|= store.ingested_logical_bytes -| before;
            engine.stats.packed_new_pack_bytes +|= store.chunks.published_pack_bytes -| packs;
            engine.stats.packed_new_manifest_bytes +|= store.published_manifest_bytes -| manifests;
        }
        break :blk try store.putFilesShared(paths, config, policy);
    } else null;
    defer if (blobs) |values| a.free(values);
    for (files, 0..) |file, i| {
        const blob = if (blobs) |values| values[i] else try ingest.ingestRevision(engine, file.path, false);
        events[i] = try ev.revisionEvent(a, ns, file.key, engine.versions.last(ns, file.key), blob, file.metadata);
        count += 1;
    }
    try engine.transactVersions(events);
    for (files, 0..) |file, i| result[i] = engine.versions.last(ns, file.key).?;
    return result;
}
