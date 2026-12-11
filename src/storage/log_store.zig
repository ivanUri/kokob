const std = @import("std");
const format = @import("../core/format.zig");
const segment = @import("segment.zig");

pub const segment_limit: usize = 64 * 1024 * 1024;
pub const ManagerError = error{NoActiveSegment, TransactionAlreadyActive, TransactionNotActive, TransactionTooLarge, SegmentSequenceGap, SegmentChainMismatch, CorruptSegment, CheckpointAheadOfLog};

pub fn LogStore(comptime Backend: type) type {
    return struct {
        const Self = @This();
        allocator: std.mem.Allocator,
        backend: Backend,
        root: []const u8,
        segment_number: u64 = 0,
        offset: u64 = 0,
        next_sequence: u64 = 1,
        previous_digest: [format.digest_size]u8 = segment.zero_digest,
        active_transaction: bool = false,
        transaction_id: [16]u8 = @splat(0),
        operation_count: u64 = 0,
        transaction_hash: std.crypto.hash.sha2.Sha256 = std.crypto.hash.sha2.Sha256.init(.{}),
        committed_transactions: u64 = 0,
        committed_operations: u64 = 0,
        generation: u64 = 0,

        pub fn init(allocator: std.mem.Allocator, backend: Backend, root: []const u8) !Self {
            var self = Self{ .allocator = allocator, .backend = backend, .root = try allocator.dupe(u8, root) };
            errdefer allocator.free(self.root);
            try self.recoverSegments();
            if (self.segment_number == 0) try self.createNextSegment();
            return self;
        }
        pub fn deinit(self: *Self) void {
            self.allocator.free(self.root);
        }
        fn segmentPath(self: *Self, number: u64) ![]u8 {
            return self.allocator.print("{s}/segments/segment-{d:0>8}.log", .{ self.root, number });
        }
        fn createNextSegment(self: *Self) !void {
            self.segment_number += 1;
            const path = try self.segmentPath(self.segment_number);
            defer self.allocator.free(path);
            try self.backend.create(path);
            self.offset = 0;
        }
        fn recoverSegments(self: *Self) !void {
            var number: u64 = 1;
            while (true) : (number += 1) {
                const path = try self.segmentPath(number);
                defer self.allocator.free(path);
                const maybe = try self.backend.readAll(path);
                if (maybe == null) break;
                const bytes = maybe.?;
                const scan = segment.scanBytesFrom(self.allocator, bytes, true, self.next_sequence, self.previous_digest) catch return error.CorruptSegment;
                defer scan.deinit(self.allocator);
                if (scan.valid_length != bytes.len) {
                    try self.backend.truncate(path, scan.valid_length);
                    try self.backend.sync(path);
                }
                self.segment_number = number;
                self.offset = scan.valid_length;
                self.next_sequence = scan.next_sequence;
                self.previous_digest = scan.last_digest;
                // Replay is performed by replay(); this pass validates global sequence and chain.
                if (scan.sealed) {
                    const next_path = try self.segmentPath(number + 1);
                    defer self.allocator.free(next_path);
                    const next = try self.backend.readAll(next_path);
                    if (next) |owned| self.allocator.free(owned);
                    if (next != null) continue;
                    self.offset = 0;
                    try self.createNextSegment();
                    break;
                }
                break;
            }
        }
        fn rotate(self: *Self) !void {
            if (self.active_transaction) return error.TransactionTooLarge;
            const footer_payload_size = segment.footer_payload_size;
            var payload: [footer_payload_size]u8 = @splat(0);
            @memcpy(payload[0..4], segment.footer_magic);
            // Empty/non-empty range is derived from segment-local record tracking below.
            std.mem.writeInt(u64, payload[4..12], self.segment_first_sequence, .little);
            std.mem.writeInt(u64, payload[12..20], self.segment_last_sequence, .little);
            std.mem.writeInt(u64, payload[20..28], self.segment_record_count, .little);
            @memcpy(payload[28..60], &self.previous_digest);
            const encoded = try format.encodeFrame(self.allocator, .segment_footer, 0, self.next_sequence, self.previous_digest, &payload);
            defer self.allocator.free(encoded);
            try self.backend.writeAt(self.current_path, self.offset, encoded);
            self.offset += encoded.len;
            self.previous_digest = format.frameDigest(encoded[0..format.header_size], &payload);
            self.next_sequence += 1;
            try self.backend.sync(self.current_path);
            self.current_path = try self.segmentPath(self.segment_number + 1);
            errdefer self.allocator.free(self.current_path);
            self.segment_number += 1;
            try self.backend.create(self.current_path);
            self.offset = 0;
            self.segment_first_sequence = 0;
            self.segment_last_sequence = 0;
            self.segment_record_count = 0;
        }
        current_path: []const u8 = "",
        segment_first_sequence: u64 = 0,
        segment_last_sequence: u64 = 0,
        segment_record_count: u64 = 0,

        fn appendRecord(self: *Self, kind: format.RecordType, payload: []const u8) !void {
            const encoded = try format.encodeFrame(self.allocator, kind, 0, self.next_sequence, self.previous_digest, payload);
            defer self.allocator.free(encoded);
            if (self.offset + encoded.len + format.header_size + segment.footer_payload_size > segment_limit) {
                try self.rotate();
            }
            try self.backend.writeAt(self.current_path, self.offset, encoded);
            self.offset += encoded.len;
            self.previous_digest = format.frameDigest(encoded[0..format.header_size], payload);
            self.next_sequence += 1;
            if (self.segment_record_count == 0) self.segment_first_sequence = self.next_sequence - 1;
            self.segment_last_sequence = self.next_sequence - 1;
            self.segment_record_count += 1;
        }

        pub fn begin(self: *Self, id: [16]u8) !void {
            if (self.active_transaction) return error.TransactionAlreadyActive;
            self.transaction_id = id;
            self.operation_count = 0;
            self.transaction_hash = std.crypto.hash.sha2.Sha256.init(.{});
            try self.appendRecord(.transaction_begin, &id);
            self.active_transaction = true;
        }
        pub fn operation(self: *Self, payload: []const u8) !void {
            if (!self.active_transaction) return error.TransactionNotActive;
            if (payload.len > format.max_record_payload - 16) return error.PayloadTooLarge;
            const bytes = try self.allocator.alloc(u8, 16 + payload.len);
            defer self.allocator.free(bytes);
            @memcpy(bytes[0..16], &self.transaction_id);
            @memcpy(bytes[16..], payload);
            try self.appendRecord(.transaction_operation, bytes);
            self.transaction_hash.update(payload);
            self.operation_count += 1;
        }
        pub fn commit(self: *Self) !void {
            if (!self.active_transaction) return error.TransactionNotActive;
            var payload: [56]u8 = @splat(0);
            @memcpy(payload[0..16], &self.transaction_id);
            std.mem.writeInt(u64, payload[16..24], self.operation_count, .little);
            var digest: [32]u8 = undefined;
            self.transaction_hash.final(&digest);
            @memcpy(payload[24..56], &digest);
            try self.appendRecord(.transaction_commit, &payload);
            try self.backend.sync(self.current_path);
            self.active_transaction = false;
            self.committed_transactions += 1;
            self.committed_operations += self.operation_count;
        }
        pub fn abort(self: *Self) void {
            self.active_transaction = false;
        }
        pub fn checkpoint(self: *Self) !void {
            const checkpoint = @import("checkpoint.zig");
            self.generation += 1;
            const value = checkpoint.Checkpoint{
                .generation = self.generation,
                .last_sequence = self.next_sequence - 1,
                .committed_transactions = self.committed_transactions,
                .committed_operations = self.committed_operations,
                .log_digest = self.previous_digest,
            };
            const path = try self.allocator.print("{s}/state/checkpoint-{d}.bin", .{ self.root, self.generation % 2 });
            defer self.allocator.free(path);
            const bytes = checkpoint.encode(value);
            try self.backend.writeAt(path, 0, &bytes);
            try self.backend.sync(path);
        }
    };
}
