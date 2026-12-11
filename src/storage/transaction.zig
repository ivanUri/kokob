const std = @import("std");
const format = @import("../core/format.zig");
const segment = @import("segment.zig");

pub const TransactionId = [16]u8;
pub const commit_payload_size = 56;

pub const Builder = struct {
    writer: *segment.Writer,
    id: TransactionId,
    hasher: std.crypto.hash.sha2.Sha256,
    operation_count: u64 = 0,
    finished: bool = false,

    pub fn begin(writer: *segment.Writer, id: TransactionId) !Builder {
        _ = try writer.append(.transaction_begin, &id);
        return .{ .writer = writer, .id = id, .hasher = std.crypto.hash.sha2.Sha256.init(.{}) };
    }
    pub fn appendOperation(self: *Builder, payload: []const u8) !void {
        if (self.finished) return error.TransactionFinished;
        if (payload.len > format.max_record_payload - self.id.len) return error.PayloadTooLarge;
        const bytes = try self.writer.allocator.alloc(u8, 16 + payload.len);
        defer self.writer.allocator.free(bytes);
        @memcpy(bytes[0..16], &self.id);
        @memcpy(bytes[16..], payload);
        _ = try self.writer.append(.transaction_operation, bytes);
        self.hasher.update(payload);
        self.operation_count += 1;
    }
    pub fn commit(self: *Builder) !void {
        if (self.finished) return error.TransactionFinished;
        var payload: [commit_payload_size]u8 = @splat(0);
        @memcpy(payload[0..16], &self.id);
        std.mem.writeInt(u64, payload[16..24], self.operation_count, .little);
        var digest: [32]u8 = undefined;
        self.hasher.final(&digest);
        @memcpy(payload[24..56], &digest);
        _ = try self.writer.append(.transaction_commit, &payload);
        try self.writer.sync();
        self.finished = true;
    }
};
test "commit payload schema has expected size" {
    try std.testing.expectEqual(@as(usize, 56), commit_payload_size);
    try std.testing.expectEqual(@as(usize, 16), @sizeOf(TransactionId));
}
