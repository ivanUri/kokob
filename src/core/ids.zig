/// Strongly typed identifiers keep logical identity separate from content identity
/// and physical storage locations.
pub const StoreId = struct { bytes: [16]u8 };
pub const NamespaceId = struct { bytes: [16]u8 };
pub const ObjectId = struct { bytes: [16]u8 };
pub const RevisionId = struct { bytes: [16]u8 };
pub const SnapshotId = struct { bytes: [16]u8 };
pub const TransactionId = struct { bytes: [16]u8 };
pub const ContentId = struct { sha256: [32]u8 };

pub const BlobId = struct { sha256: [32]u8 };
pub const ChunkId = struct { sha256: [32]u8 };
pub const PackId = struct { number: u64 };

pub const Sequence = u64;

test "logical and content identifiers are distinct types" {
    try @import("std").testing.expect(@sizeOf(ObjectId) == 16);
    try @import("std").testing.expect(@sizeOf(ContentId) == 32);
    try @import("std").testing.expect(BlobId != ChunkId);
    try @import("std").testing.expect(@sizeOf(PackId) == 8);
}
