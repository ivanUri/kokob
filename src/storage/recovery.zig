const std = @import("std");
const format = @import("../core/format.zig");
const segment = @import("segment.zig");
const transaction = @import("transaction.zig");

pub const Summary = struct {
    committed_transactions: u64 = 0,
    committed_operations: u64 = 0,
    last_committed_sequence: u64 = 0,
    last_committed_digest: [format.digest_size]u8 = segment.zero_digest,
    ignored_incomplete_transactions: u64 = 0,
};
const Pending = struct { payload: []const u8 };

/// Applies only committed operations. apply(context, transaction_id, payload).
pub fn recover(allocator: std.mem.Allocator, scan: *const segment.Scan, context: anytype, comptime apply: anytype) !Summary {
    var result: Summary = .{};
    var active = false;
    var id: transaction.TransactionId = undefined;
    var pending: std.ArrayList(Pending) = .empty;
    defer pending.deinit(allocator);
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});

    for (scan.records) |record| {
        switch (record.header.record_type) {
            .transaction_begin => {
                if (active or record.payload.len != 16) return error.InvalidTransactionSequence;
                @memcpy(&id, record.payload);
                pending.clearRetainingCapacity();
                hasher = std.crypto.hash.sha2.Sha256.init(.{});
                active = true;
            },
            .transaction_operation => {
                if (!active or record.payload.len < 16) return error.InvalidTransactionSequence;
                if (!std.mem.eql(u8, record.payload[0..16], &id)) return error.TransactionIdMismatch;
                const payload = record.payload[16..];
                hasher.update(payload);
                try pending.append(allocator, .{ .payload = payload });
            },
            .transaction_commit => {
                if (!active or record.payload.len != transaction.commit_payload_size) return error.InvalidTransactionSequence;
                if (!std.mem.eql(u8, record.payload[0..16], &id)) return error.TransactionIdMismatch;
                const count = std.mem.readInt(u64, record.payload[16..24], .little);
                if (count != @as(u64, @intCast(pending.items.len))) return error.TransactionOperationCountMismatch;
                var digest: [32]u8 = undefined;
                hasher.final(&digest);
                if (!std.mem.eql(u8, &digest, record.payload[24..56])) return error.TransactionDigestMismatch;
                for (pending.items) |op| try apply(context, id, op.payload);
                result.committed_transactions += 1;
                result.committed_operations += count;
                result.last_committed_sequence = record.header.sequence;
                result.last_committed_digest = record.digest;
                active = false;
                pending.clearRetainingCapacity();
            },
            .segment_footer => {},
            else => return error.UnexpectedRecordType,
        }
    }
    if (active) result.ignored_incomplete_transactions = 1;
    return result;
}

test "recovery discards incomplete transaction tail" {
    const a = std.testing.allocator;
    const id: transaction.TransactionId = @splat(1);
    const frame = try format.encodeFrame(a, .transaction_begin, 0, 1, segment.zero_digest, &id);
    defer a.free(frame);
    const bytes = try a.dupe(u8, frame);
    const scan = try segment.scanBytes(a, bytes, false);
    defer scan.deinit(a);
    const Context = struct { pub fn apply(_: *@This(), _: transaction.TransactionId, _: []const u8) !void {} };
    var ctx: Context = .{};
    const result = try recover(a, &scan, &ctx, Context.apply);
    try std.testing.expectEqual(@as(u64, 0), result.committed_transactions);
    try std.testing.expectEqual(@as(u64, 1), result.ignored_incomplete_transactions);
}
