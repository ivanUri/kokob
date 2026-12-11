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
pub const max_pending_operations: usize = 4096;
pub const max_pending_payload_bytes: usize = 60 * 1024 * 1024;

/// Applies only committed operations. apply(context, transaction_id, payload).
pub fn recover(allocator: std.mem.Allocator, scan: *const segment.Scan, context: anytype, comptime apply: anytype) !Summary {
    var result: Summary = .{};
    var active = false;
    var id: transaction.TransactionId = undefined;
    var pending: std.ArrayList(Pending) = .empty;
    defer pending.deinit(allocator);
    var pending_payload_bytes: usize = 0;
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});

    for (scan.records) |record| {
        switch (record.header.record_type) {
            .transaction_begin => {
                if (active or record.payload.len != 16) return error.InvalidTransactionSequence;
                @memcpy(&id, record.payload);
                pending.clearRetainingCapacity();
                pending_payload_bytes = 0;
                hasher = std.crypto.hash.sha2.Sha256.init(.{});
                active = true;
            },
            .transaction_operation => {
                if (!active or record.payload.len < 16) return error.InvalidTransactionSequence;
                if (!std.mem.eql(u8, record.payload[0..16], &id)) return error.TransactionIdMismatch;
                const payload = record.payload[16..];
                if (pending.items.len >= max_pending_operations) return error.TransactionOperationLimitExceeded;
                pending_payload_bytes = std.math.add(usize, pending_payload_bytes, payload.len) catch return error.TransactionPayloadLimitExceeded;
                if (pending_payload_bytes > max_pending_payload_bytes) return error.TransactionPayloadLimitExceeded;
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
                pending_payload_bytes = 0;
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


test "recovery applies committed transaction operations only after digest validation" {
    const a = std.testing.allocator;
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(a);
    const id: transaction.TransactionId = @splat(9);
    var previous = segment.zero_digest;
    var seq: u64 = 1;

    const begin = try format.encodeFrame(a, .transaction_begin, 0, seq, previous, &id);
    defer a.free(begin);
    try bytes.appendSlice(a, begin);
    previous = format.frameDigest(begin[0..format.header_size], &id);
    seq += 1;

    var operation_payload: [21]u8 = undefined;
    @memcpy(operation_payload[0..16], &id);
    @memcpy(operation_payload[16..], "hello");
    const operation = try format.encodeFrame(a, .transaction_operation, 0, seq, previous, &operation_payload);
    defer a.free(operation);
    try bytes.appendSlice(a, operation);
    previous = format.frameDigest(operation[0..format.header_size], &operation_payload);
    seq += 1;

    var op_hash = std.crypto.hash.sha2.Sha256.init(.{});
    op_hash.update("hello");
    var op_digest: [32]u8 = undefined;
    op_hash.final(&op_digest);
    var commit_payload: [transaction.commit_payload_size]u8 = @splat(0);
    @memcpy(commit_payload[0..16], &id);
    std.mem.writeInt(u64, commit_payload[16..24], 1, .little);
    @memcpy(commit_payload[24..56], &op_digest);
    const commit = try format.encodeFrame(a, .transaction_commit, 0, seq, previous, &commit_payload);
    defer a.free(commit);
    try bytes.appendSlice(a, commit);

    const scan_bytes = try a.dupe(u8, bytes.items);
    const scan = try segment.scanBytes(a, scan_bytes, false);
    defer scan.deinit(a);
    const Context = struct {
        count: usize = 0,
        pub fn apply(self: *@This(), _: transaction.TransactionId, payload: []const u8) !void {
            try std.testing.expectEqualStrings("hello", payload);
            self.count += 1;
        }
    };
    var context: Context = .{};
    const summary = try recover(a, &scan, &context, Context.apply);
    try std.testing.expectEqual(@as(u64, 1), summary.committed_transactions);
    try std.testing.expectEqual(@as(u64, 1), summary.committed_operations);
    try std.testing.expectEqual(@as(usize, 1), context.count);
}
