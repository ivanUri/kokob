/// Strongly typed identifiers keep logical identity separate from content identity
/// and physical storage locations.
pub const StoreId = struct { bytes: [16]u8 };
pub const NamespaceId = struct { bytes: [16]u8 };
pub const ObjectId = struct { bytes: [16]u8 };
pub const RevisionId = struct { bytes: [16]u8 };
pub const SnapshotId = struct { bytes: [16]u8 };
pub const TransactionId = struct { bytes: [16]u8 };
pub const ContentId = struct { sha256: [32]u8 };

pub const BlobId = struct {
    sha256: [32]u8,
    pub fn fromHex(hex: []const u8) !BlobId {
        if (hex.len != 64) return error.InvalidContentId;
        var result: BlobId = undefined;
        for (&result.sha256, 0..) |*byte, i| {
            byte.* = ((try nibble(hex[i * 2])) << 4) | (try nibble(hex[i * 2 + 1]));
        }
        return result;
    }
    fn nibble(byte: u8) !u8 {
        return switch (byte) { '0'...'9' => byte - '0', 'a'...'f' => byte - 'a' + 10, else => error.InvalidContentId };
    }
};
pub const ChunkId = struct { sha256: [32]u8 };
pub const PackId = struct { number: u64 };

pub const Sequence = u64;

test "logical and content identifiers are distinct types" {
    try @import("std").testing.expect(@sizeOf(ObjectId) == 16);
    try @import("std").testing.expect(@sizeOf(ContentId) == 32);
    try @import("std").testing.expect(BlobId != ChunkId);
    try @import("std").testing.expect(@sizeOf(PackId) == 8);
}

test "blob id canonical hex parsing" {
    const std = @import("std");
    const digest = try BlobId.fromHex("abababababababababababababababababababababababababababababababab");
    try std.testing.expectEqual(@as([32]u8, @splat(0xab)), digest.sha256);
    try std.testing.expectError(error.InvalidContentId, BlobId.fromHex("ABABABABABABABABABABABABABABABABABABABABABABABABABABABABABABABAB"));
    try std.testing.expectError(error.InvalidContentId, BlobId.fromHex("ab"));
}
