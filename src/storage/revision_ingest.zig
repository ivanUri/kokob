//! Content ingestion shared by versioned storage; publication remains in Engine.
const ids = @import("../core/ids.zig");
const objects = @import("object_store.zig");

pub fn ingestRevision(engine: anytype, input_path: []const u8, is_packed: bool) !ids.BlobId {
        return if (is_packed) blk: {
            const store=try engine.contentStore(true);
            const before=store.ingested_logical_bytes;
        const before_pack=store.chunks.published_pack_bytes;
        const before_manifest=store.published_manifest_bytes;
            const id=try store.putFileId(input_path,.{},null);
            engine.stats.packed_ingested_logical_bytes +|= store.ingested_logical_bytes -| before;
        engine.stats.packed_new_pack_bytes +|= store.chunks.published_pack_bytes -| before_pack;
        engine.stats.packed_new_manifest_bytes +|= store.published_manifest_bytes -| before_manifest;
            break :blk id;
        } else blk: {
            const result = try objects.putFile(engine.allocator, engine.io, engine.root, input_path);
            engine.stats.loose_ingested_bytes +|= result.size;
        if(result.published_new)engine.stats.loose_new_payload_bytes +|= result.size;
            break :blk try ids.BlobId.fromHex(&result.digest);
        };

}
