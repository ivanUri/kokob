const std = @import("std");
const format = @import("../core/format.zig");
const segment = @import("segment.zig");

pub const segment_limit: usize = 64 * 1024 * 1024;
pub const ManagerError = error{ NoActiveSegment, TransactionAlreadyActive, TransactionNotActive, TransactionTooLarge, SegmentSequenceGap, SegmentChainMismatch, CorruptSegment, CheckpointAheadOfLog };

/// Record scans remain mandatory for hash-chain integrity. This helper only
/// avoids re-walking the already validated prefix when selecting the suffix
/// that may be decoded/applied after a derived checkpoint.
fn firstRecordAtOrAfter(records: []const segment.RecordView, sequence: u64) usize {
    var low: usize = 0;
    var high: usize = records.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        if (records[middle].header.sequence <= sequence) low = middle + 1 else high = middle;
    }
    return low;
}

pub fn LogStore(comptime Backend: type, comptime max_bytes: usize) type {
    return struct {
        const Self = @This();
        allocator: std.mem.Allocator,
        backend: Backend,
        root: []const u8,
        segment_number: u64 = 0,
        offset: usize = 0,
        next_sequence: u64 = 1,
        previous_digest: [format.digest_size]u8 = segment.zero_digest,
        active_transaction: bool = false,
        transaction_id: [16]u8 = @splat(0),
        operation_count: u64 = 0,
        transaction_hash: std.crypto.hash.sha2.Sha256 = std.crypto.hash.sha2.Sha256.init(.{}),
        committed_transactions: u64 = 0,
        committed_operations: u64 = 0,
        generation: u64 = 0,
        checkpoint_valid: bool = false,
        invalid_checkpoint_slots: u64 = 0,
        invalid_checkpoint_slot_mask: u8 = 0,
        checkpoint_sequence: u64 = 0,
        checkpoint_transactions: u64 = 0,
        checkpoint_operations: u64 = 0,
        checkpoint_digest: [format.digest_size]u8 = segment.zero_digest,
        poisoned: bool = false,
        current_path: []const u8 = "",
        segment_first_sequence: u64 = 0,
        segment_last_sequence: u64 = 0,
        segment_record_count: u64 = 0,
        read_only: bool = false,
        needs_recovery: bool = false,
        incomplete_transactions: u64 = 0,
        reserved_operation_count: usize = 0,
        reserved_payload_bytes: usize = 0,
        appended_payload_bytes: usize = 0,

        pub fn init(allocator: std.mem.Allocator, backend: Backend, root: []const u8) !Self {
            return initMode(allocator, backend, root, false);
        }
        pub fn initReadOnly(allocator: std.mem.Allocator, backend: Backend, root: []const u8) !Self {
            return initMode(allocator, backend, root, true);
        }
        fn initMode(allocator: std.mem.Allocator, backend: Backend, root: []const u8, read_only: bool) !Self {
            var self = Self{ .allocator = allocator, .backend = backend, .root = try allocator.dupe(u8, root), .read_only = read_only };
            errdefer allocator.free(self.root);
            errdefer if (self.current_path.len != 0) allocator.free(self.current_path);
            if (read_only) try self.backend.acquireReadLock(root) else try self.backend.acquireLock(root);
            errdefer self.backend.releaseLock();
            if (read_only) {
                try self.recoverSegmentsReadOnly();
            } else {
                try self.recoverSegments();
                if (self.segment_number == 0) try self.createNextSegment();
            }
            try self.validateCheckpoint();
            return self;
        }
        pub fn deinit(self: *Self) void {
            if (self.current_path.len != 0) self.allocator.free(self.current_path);
            self.backend.releaseLock();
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
            self.current_path = try self.allocator.dupe(u8, path);
            self.offset = 0;
            self.segment_first_sequence = 0;
            self.segment_last_sequence = 0;
            self.segment_record_count = 0;
        }
        fn recoverSegments(self: *Self) !void {
            const count = try self.backend.segmentCount(self.root);
            var number: u64 = 1;
            while (number <= count) : (number += 1) {
                const path = try self.segmentPath(number);
                defer self.allocator.free(path);
                const bytes = try self.backend.readAll(path) orelse return error.SegmentSequenceGap;
                var scan = segment.scanBytesFrom(self.allocator, bytes, number == count, self.next_sequence, self.previous_digest) catch {
                    self.allocator.free(bytes);
                    return error.CorruptSegment;
                };
                defer scan.deinit(self.allocator);
                // A transaction is never allowed to cross a segment boundary. If the
                // process died before Commit, remove the entire transaction, not just
                // a torn final frame, before accepting new appends.
                var pending_begin: ?usize = null;
                for (scan.records) |record| {
                    switch (record.header.record_type) {
                        .transaction_begin => {
                            if (pending_begin != null) return error.CorruptSegment;
                            pending_begin = record.offset;
                        },
                        .transaction_commit => {
                            if (pending_begin == null) return error.CorruptSegment;
                            pending_begin = null;
                        },
                        .transaction_operation => if (pending_begin == null) return error.CorruptSegment,
                        else => if (pending_begin != null) return error.CorruptSegment,
                    }
                }
                if (number < count and (!scan.sealed or pending_begin != null)) return error.UnsealedNonFinalSegment;
                if (scan.sealed and (pending_begin != null or scan.valid_length != scan.bytes.len)) return error.CorruptSegment;
                if (pending_begin) |begin_offset| {
                    try self.backend.truncate(path, @intCast(begin_offset));
                    try self.backend.sync(path);
                    const repaired = try self.backend.readAll(path) orelse return error.CorruptSegment;
                    const repaired_scan = segment.scanBytesFrom(self.allocator, repaired, false, self.next_sequence, self.previous_digest) catch |err| {
                        self.allocator.free(repaired);
                        return err;
                    };
                    scan.deinit(self.allocator);
                    scan = repaired_scan;
                }
                if (scan.valid_length != scan.bytes.len) {
                    try self.backend.truncate(path, scan.valid_length);
                    try self.backend.sync(path);
                }
                self.segment_number = number;
                self.offset = scan.valid_length;
                self.next_sequence = scan.next_sequence;
                self.previous_digest = scan.last_digest;
                self.segment_first_sequence = scan.first_sequence;
                self.segment_last_sequence = scan.last_sequence;
                self.segment_record_count = scan.record_count;
                if (scan.sealed) {
                    if (number < count) continue;
                    try self.createNextSegment();
                    return;
                }
                self.current_path = try self.allocator.dupe(u8, path);
                return;
            }
        }
        fn recoverSegmentsReadOnly(self: *Self) !void {
            var number: u64 = 1;
            const count = try self.backend.segmentCount(self.root);
            if (count == 0) return error.StoreNotInitialized;
            while (number <= count) : (number += 1) {
                const path = try self.segmentPath(number);
                defer self.allocator.free(path);
                const bytes = try self.backend.readAll(path) orelse return error.SegmentSequenceGap;
                const scan = segment.scanBytesFrom(self.allocator, bytes, number == count, self.next_sequence, self.previous_digest) catch |err| {
                    self.allocator.free(bytes);
                    return err;
                };
                defer scan.deinit(self.allocator);
                var transaction_open = false;
                for (scan.records) |record| {
                    switch (record.header.record_type) {
                        .transaction_begin => {
                            if (transaction_open) return error.CorruptSegment;
                            transaction_open = true;
                        },
                        .transaction_operation => if (!transaction_open) return error.CorruptSegment,
                        .transaction_commit => {
                            if (!transaction_open) return error.CorruptSegment;
                            transaction_open = false;
                        },
                        else => if (transaction_open) return error.CorruptSegment,
                    }
                }
                if (transaction_open) {
                    if (number < count) return error.CorruptSegment;
                    self.needs_recovery = true;
                }
                if (scan.valid_length != scan.bytes.len) {
                    if (number < count) return error.CorruptSegment;
                    self.needs_recovery = true;
                }
                if (number < count and !scan.sealed) return error.UnsealedNonFinalSegment;
                self.segment_number = number;
                self.offset = scan.valid_length;
                self.next_sequence = scan.next_sequence;
                self.previous_digest = scan.last_digest;
                self.segment_first_sequence = scan.first_sequence;
                self.segment_last_sequence = scan.last_sequence;
                self.segment_record_count = scan.record_count;
                if (number < count) continue;
                return;
            }
        }

        pub fn replay(self: *Self, context: anytype, comptime apply: anytype) !@import("recovery.zig").Summary {
            const recovery = @import("recovery.zig");
            var total: recovery.Summary = .{};
            var number: u64 = 1;
            var sequence: u64 = 1;
            var previous = segment.zero_digest;
            while (number <= self.segment_number) : (number += 1) {
                const path = try self.segmentPath(number);
                defer self.allocator.free(path);
                const bytes = (try self.backend.readAll(path)) orelse return error.MissingSegment;
                const scan = segment.scanBytesFrom(self.allocator, bytes, self.read_only and number == self.segment_number, sequence, previous) catch |err| {
                    self.allocator.free(bytes);
                    return err;
                };
                defer scan.deinit(self.allocator);
                const part = try recovery.recover(self.allocator, &scan, context, apply);
                total.committed_transactions += part.committed_transactions;
                total.committed_operations += part.committed_operations;
                if (part.committed_transactions != 0) {
                    total.last_committed_sequence = part.last_committed_sequence;
                    total.last_committed_digest = part.last_committed_digest;
                }
                total.ignored_incomplete_transactions += part.ignored_incomplete_transactions;
                sequence = scan.next_sequence;
                previous = scan.last_digest;
            }
            self.committed_transactions = total.committed_transactions;
            self.committed_operations = total.committed_operations;
            return total;
        }

        /// Restore from a validated catalog checkpoint and apply only committed
        /// operations after its WAL anchor. The prefix is still scanned for chain
        /// integrity; only transaction decoding/application is skipped.
        pub fn replayAfterCheckpoint(self: *Self, context: anytype, comptime apply: anytype) !@import("recovery.zig").Summary {
            if (!self.checkpoint_valid) return self.replay(context, apply);
            const recovery = @import("recovery.zig");
            var total: recovery.Summary = .{
                .committed_transactions = self.checkpoint_transactions,
                .committed_operations = self.checkpoint_operations,
                .last_committed_sequence = self.checkpoint_sequence,
                .last_committed_digest = self.checkpoint_digest,
            };
            var number: u64 = 1;
            var sequence: u64 = 1;
            var previous = segment.zero_digest;
            while (number <= self.segment_number) : (number += 1) {
                const path = try self.segmentPath(number);
                defer self.allocator.free(path);
                const bytes = (try self.backend.readAll(path)) orelse return error.MissingSegment;
                const scan = segment.scanBytesFrom(self.allocator, bytes, self.read_only and number == self.segment_number, sequence, previous) catch |err| {
                    self.allocator.free(bytes);
                    return err;
                };
                defer scan.deinit(self.allocator);
                const first_suffix = firstRecordAtOrAfter(scan.records, self.checkpoint_sequence);
                if (first_suffix < scan.records.len) {
                    var suffix = scan;
                    suffix.records = scan.records[first_suffix..];
                    const part = try recovery.recover(self.allocator, &suffix, context, apply);
                    total.committed_transactions += part.committed_transactions;
                    total.committed_operations += part.committed_operations;
                    if (part.committed_transactions != 0) {
                        total.last_committed_sequence = part.last_committed_sequence;
                        total.last_committed_digest = part.last_committed_digest;
                    }
                    total.ignored_incomplete_transactions += part.ignored_incomplete_transactions;
                }
                sequence = scan.next_sequence;
                previous = scan.last_digest;
            }
            self.committed_transactions = total.committed_transactions;
            self.committed_operations = total.committed_operations;
            return total;
        }

        /// Shadow only: validate the exact selected checkpoint boundary,
        /// replay the complete prefix, compare it before applying any suffix.
        /// No live counters or checkpoint state are modified.
        pub fn replayCheckpointShadow(self: *Self, prefix: anytype, candidate: anytype, comptime apply: anytype, comptime equivalent: anytype) !struct { prefix_matches: bool, suffix_operations: u64 } {
            if (!self.checkpoint_valid) return error.CheckpointUnavailable;
            if (self.active_transaction or self.poisoned) return error.WriterBusy;
            const recovery = @import("recovery.zig");
            var prefix_tx: u64 = 0;
            var prefix_ops: u64 = 0;
            var suffix_tx: u64 = 0;
            var suffix_ops: u64 = 0;
            var found = self.checkpoint_sequence == 0;
            var matches = false;
            if (found) {
                if (self.checkpoint_transactions != 0 or self.checkpoint_operations != 0 or !std.mem.eql(u8, &self.checkpoint_digest, &segment.zero_digest)) return error.InvalidVersionCheckpointAnchor;
                matches = equivalent(prefix, candidate);
            }
            var number: u64 = 1;
            var sequence: u64 = 1;
            var previous = segment.zero_digest;
            while (number <= self.segment_number) : (number += 1) {
                const path = try self.segmentPath(number);
                defer self.allocator.free(path);
                const bytes = (try self.backend.readAll(path)) orelse return error.MissingSegment;
                const scan = segment.scanBytesFrom(self.allocator, bytes, self.read_only and number == self.segment_number, sequence, previous) catch |err| {
                    self.allocator.free(bytes);
                    return err;
                };
                defer scan.deinit(self.allocator);
                var split: usize = 0;
                if (!found) {
                    while (split < scan.records.len and scan.records[split].header.sequence <= self.checkpoint_sequence) : (split += 1) {}
                    if (split != 0) {
                        var head = scan;
                        head.records = scan.records[0..split];
                        const result = try recovery.recover(self.allocator, &head, prefix, apply);
                        if (result.ignored_incomplete_transactions != 0) return error.InvalidVersionCheckpointAnchor;
                        prefix_tx += result.committed_transactions;
                        prefix_ops += result.committed_operations;
                        const last = scan.records[split - 1];
                        if (last.header.sequence == self.checkpoint_sequence) {
                            if ((last.header.record_type != .transaction_commit and last.header.record_type != .segment_footer) or
                                !std.mem.eql(u8, &last.digest, &self.checkpoint_digest) or
                                prefix_tx != self.checkpoint_transactions or prefix_ops != self.checkpoint_operations) return error.InvalidVersionCheckpointAnchor;
                            found = true;
                            matches = equivalent(prefix, candidate);
                        }
                    }
                    if (!found and split != scan.records.len) return error.InvalidVersionCheckpointAnchor;
                }
                if (found and split < scan.records.len) {
                    var tail = scan;
                    tail.records = scan.records[split..];
                    // Continue the independently replayed prefix even when
                    // candidate diverges. Never let its bytes affect WAL validation.
                    const result = try recovery.recover(self.allocator, &tail, prefix, apply);
                    suffix_tx += result.committed_transactions;
                    suffix_ops += result.committed_operations;
                    if (matches) _ = try recovery.recover(self.allocator, &tail, candidate, apply);
                }
                sequence = scan.next_sequence;
                previous = scan.last_digest;
            }
            if (!found or prefix_tx + suffix_tx != self.committed_transactions or prefix_ops + suffix_ops != self.committed_operations) return error.InvalidVersionCheckpointAnchor;
            return .{ .prefix_matches = matches, .suffix_operations = suffix_ops };
        }

        /// Re-scan every segment, validate the global hash chain and validate
        /// every transaction digest without mutating the Engine catalog.
        pub fn verifyIntegrity(self: *Self) !void {
            const recovery = @import("recovery.zig");
            const Noop = struct {
                pub fn apply(_: *@This(), _: [16]u8, _: []const u8) !void {}
            };
            self.incomplete_transactions = 0;
            var number: u64 = 1;
            var sequence: u64 = 1;
            var previous = segment.zero_digest;
            while (number <= self.segment_number) : (number += 1) {
                const path = try self.segmentPath(number);
                defer self.allocator.free(path);
                const bytes = (try self.backend.readAll(path)) orelse return error.MissingSegment;
                const scan = segment.scanBytesFrom(self.allocator, bytes, self.read_only and number == self.segment_number, sequence, previous) catch |err| {
                    self.allocator.free(bytes);
                    return err;
                };
                defer scan.deinit(self.allocator);
                if (scan.valid_length != scan.bytes.len) self.needs_recovery = true;
                if (number < self.segment_number and !scan.sealed) return error.UnsealedNonFinalSegment;
                var context: Noop = .{};
                const summary = try recovery.recover(self.allocator, &scan, &context, Noop.apply);
                self.incomplete_transactions += summary.ignored_incomplete_transactions;
                if (summary.ignored_incomplete_transactions != 0) self.needs_recovery = true;
                sequence = scan.next_sequence;
                previous = scan.last_digest;
            }
        }

        pub fn validateCheckpoint(self: *Self) !void {
            const checkpoint_mod = @import("checkpoint.zig");
            self.invalid_checkpoint_slots = 0;
            self.invalid_checkpoint_slot_mask = 0;
            var candidates: [2]?checkpoint_mod.Checkpoint = .{ null, null };
            for ([_]u8{ 0, 1 }) |slot| {
                const path = try self.allocator.print("{s}/state/checkpoint-{d}.bin", .{ self.root, slot });
                defer self.allocator.free(path);
                const bytes = try self.backend.readAll(path) orelse continue;
                defer self.allocator.free(bytes);
                const decoded = checkpoint_mod.decode(bytes) catch {
                    self.invalid_checkpoint_slots += 1;
                    self.invalid_checkpoint_slot_mask |= if (slot == 0) 1 else 2;
                    continue;
                };
                if (decoded.generation % 2 != slot) {
                    self.invalid_checkpoint_slots += 1;
                    self.invalid_checkpoint_slot_mask |= if (slot == 0) 1 else 2;
                    continue;
                }
                candidates[slot] = decoded;
            }
            if (candidates[1] != null and (candidates[0] == null or candidates[1].?.generation > candidates[0].?.generation)) std.mem.swap(?checkpoint_mod.Checkpoint, &candidates[0], &candidates[1]);
            for (candidates) |candidate| {
                const cp = candidate orelse continue;
                self.generation = @max(self.generation, cp.generation);
                if (cp.last_sequence == 0 and cp.committed_transactions == 0 and cp.committed_operations == 0 and std.mem.eql(u8, &cp.log_digest, &segment.zero_digest)) {
                    self.generation = cp.generation;
                    self.checkpoint_valid = true;
                    self.checkpoint_sequence = cp.last_sequence;
                    self.checkpoint_transactions = cp.committed_transactions;
                    self.checkpoint_operations = cp.committed_operations;
                    self.checkpoint_digest = cp.log_digest;
                    return;
                }
                var sequence: u64 = 1;
                var previous = segment.zero_digest;
                var found = false;
                var committed_transactions: u64 = 0;
                var committed_operations: u64 = 0;
                var number: u64 = 1;
                while (number <= self.segment_number) : (number += 1) {
                    const path = try self.segmentPath(number);
                    defer self.allocator.free(path);
                    const bytes = (try self.backend.readAll(path)) orelse return error.MissingSegment;
                    const scan = segment.scanBytesFrom(self.allocator, bytes, self.read_only and number == self.segment_number, sequence, previous) catch |err| {
                        self.allocator.free(bytes);
                        return err;
                    };
                    defer scan.deinit(self.allocator);
                    for (scan.records) |record| {
                        if (record.header.sequence > cp.last_sequence) break;
                        if (record.header.record_type == .transaction_commit) committed_transactions += 1;
                        if (record.header.record_type == .transaction_operation) committed_operations += 1;
                        if (record.header.sequence == cp.last_sequence and (record.header.record_type == .transaction_commit or record.header.record_type == .segment_footer) and std.mem.eql(u8, &record.digest, &cp.log_digest)) {
                            found = true;
                            break;
                        }
                    }
                    sequence = scan.next_sequence;
                    previous = scan.last_digest;
                    if (found) break;
                }
                self.checkpoint_valid = found and
                    committed_transactions == cp.committed_transactions and
                    committed_operations == cp.committed_operations;
                if (self.checkpoint_valid) {
                    self.checkpoint_sequence = cp.last_sequence;
                    self.checkpoint_transactions = cp.committed_transactions;
                    self.checkpoint_operations = cp.committed_operations;
                    self.checkpoint_digest = cp.log_digest;
                    self.generation = cp.generation;
                    return;
                }
                self.invalid_checkpoint_slots += 1;
                self.invalid_checkpoint_slot_mask |= if (cp.generation % 2 == 0) 1 else 2;
            }
        }

        fn rotate(self: *Self) !void {
            if (self.active_transaction) return error.TransactionTooLarge;
            if (self.poisoned) return error.WriterPoisoned;
            var payload: [segment.footer_payload_size]u8 = @splat(0);
            @memcpy(payload[0..4], segment.footer_magic);
            std.mem.writeInt(u64, payload[4..12], self.segment_first_sequence, .little);
            std.mem.writeInt(u64, payload[12..20], self.segment_last_sequence, .little);
            std.mem.writeInt(u64, payload[20..28], self.segment_record_count, .little);
            @memcpy(payload[28..60], &self.previous_digest);
            const encoded = try format.encodeFrame(self.allocator, .segment_footer, 0, self.next_sequence, self.previous_digest, &payload);
            defer self.allocator.free(encoded);
            self.backend.writeAt(self.current_path, @intCast(self.offset), encoded) catch |err| {
                self.poisoned = true;
                return err;
            };
            @import("crash_hook.zig").hit("segment-footer-written");
            self.offset += encoded.len;
            self.previous_digest = format.frameDigest(encoded[0..format.header_size], &payload);
            self.next_sequence += 1;
            self.backend.sync(self.current_path) catch |err| {
                self.poisoned = true;
                return err;
            };
            @import("crash_hook.zig").hit("segment-footer-synced");
            errdefer self.poisoned = true;
            const next_path = try self.segmentPath(self.segment_number + 1);
            errdefer self.allocator.free(next_path);
            try self.backend.create(next_path);
            self.allocator.free(self.current_path);
            self.segment_number += 1;
            self.current_path = next_path;
            self.offset = 0;
            self.segment_first_sequence = 0;
            self.segment_last_sequence = 0;
            self.segment_record_count = 0;
        }

        fn appendRecord(self: *Self, kind: format.RecordType, payload: []const u8) !void {
            if (self.poisoned) return error.WriterPoisoned;
            const required = format.header_size + payload.len;
            if (self.offset + required + format.header_size + segment.footer_payload_size > max_bytes) try self.rotate();
            const encoded = try format.encodeFrame(self.allocator, kind, 0, self.next_sequence, self.previous_digest, payload);
            defer self.allocator.free(encoded);
            self.backend.writeAt(self.current_path, self.offset, encoded) catch |err| {
                self.poisoned = true;
                return err;
            };
            self.offset += encoded.len;
            self.previous_digest = format.frameDigest(encoded[0..format.header_size], payload);
            self.next_sequence += 1;
            if (self.segment_record_count == 0) self.segment_first_sequence = self.next_sequence - 1;
            self.segment_last_sequence = self.next_sequence - 1;
            self.segment_record_count += 1;
        }

        pub fn begin(self: *Self, id: [16]u8) !void {
            return self.beginReserved(id, 0);
        }
        pub const max_batch_operations: usize = 4096;
        pub const max_batch_payload_bytes: usize = if (max_bytes > 404) @min(max_bytes - 404, 60 * 1024 * 1024) else 0;

        pub fn beginReserved(self: *Self, id: [16]u8, operation_payload_bytes: usize) !void {
            return self.beginReservedBatch(id, 1, operation_payload_bytes);
        }
        pub fn beginReservedBatch(self: *Self, id: [16]u8, operation_count: usize, operation_payload_bytes: usize) !void {
            if (self.read_only) return error.ReadOnly;
            if (self.active_transaction) return error.TransactionAlreadyActive;
            if (self.poisoned) return error.WriterPoisoned;
            if (operation_count == 0 or operation_count > max_batch_operations) return error.InvalidBatchOperationCount;
            if (operation_payload_bytes > max_batch_payload_bytes) return error.TransactionTooLarge;
            const per_operation = format.header_size + 16;
            const operation_headers = std.math.mul(usize, operation_count, per_operation) catch return error.TransactionTooLarge;
            const required = (format.header_size + 16) + operation_headers + operation_payload_bytes +
                (format.header_size + 56) + (format.header_size + segment.footer_payload_size);
            if (required > max_bytes) return error.TransactionTooLarge;
            if (self.offset + required > max_bytes) try self.rotate();
            self.transaction_id = id;
            self.operation_count = 0;
            self.reserved_operation_count = operation_count;
            self.reserved_payload_bytes = operation_payload_bytes;
            self.appended_payload_bytes = 0;
            self.transaction_hash = std.crypto.hash.sha2.Sha256.init(.{});
            try self.appendRecord(.transaction_begin, &id);
            self.active_transaction = true;
        }
        pub fn commitBatch(self: *Self, id: [16]u8, operations: []const []const u8) !void {
            if (operations.len == 0 or operations.len > max_batch_operations) return error.InvalidBatchOperationCount;
            var total_bytes: usize = 0;
            for (operations) |payload| {
                if (payload.len > format.max_record_payload - 16) return error.PayloadTooLarge;
                total_bytes = std.math.add(usize, total_bytes, payload.len) catch return error.TransactionTooLarge;
            }
            try self.beginReservedBatch(id, operations.len, total_bytes);
            errdefer self.abort();
            for (operations) |payload| try self.operation(payload);
            try self.commit();
        }
        pub fn operation(self: *Self, payload: []const u8) !void {
            if (!self.active_transaction) return error.TransactionNotActive;
            if (self.poisoned) return error.WriterPoisoned;
            if (self.operation_count >= self.reserved_operation_count) return error.TransactionReservationExceeded;
            if (payload.len > format.max_record_payload - 16) return error.PayloadTooLarge;
            if (payload.len > self.reserved_payload_bytes - self.appended_payload_bytes) return error.TransactionReservationExceeded;
            const bytes = try self.allocator.alloc(u8, 16 + payload.len);
            defer self.allocator.free(bytes);
            @memcpy(bytes[0..16], &self.transaction_id);
            @memcpy(bytes[16..], payload);
            try self.appendRecord(.transaction_operation, bytes);
            self.transaction_hash.update(payload);
            self.operation_count += 1;
            self.appended_payload_bytes += payload.len;
        }
        pub fn commit(self: *Self) !void {
            if (!self.active_transaction) return error.TransactionNotActive;
            if (self.poisoned) return error.WriterPoisoned;
            if (self.operation_count != self.reserved_operation_count or self.appended_payload_bytes != self.reserved_payload_bytes) return error.TransactionReservationIncomplete;
            var payload: [56]u8 = @splat(0);
            @memcpy(payload[0..16], &self.transaction_id);
            std.mem.writeInt(u64, payload[16..24], self.operation_count, .little);
            var digest: [32]u8 = undefined;
            self.transaction_hash.final(&digest);
            @memcpy(payload[24..56], &digest);
            try self.appendRecord(.transaction_commit, &payload);
            @import("crash_hook.zig").hit("wal-commit-written");
            self.backend.sync(self.current_path) catch |err| {
                self.poisoned = true;
                return err;
            };
            self.active_transaction = false;
            self.reserved_operation_count = 0;
            self.reserved_payload_bytes = 0;
            self.appended_payload_bytes = 0;
            self.committed_transactions += 1;
            self.committed_operations += self.operation_count;
        }
        pub fn abort(self: *Self) void {
            if (self.active_transaction) self.poisoned = true;
            self.active_transaction = false;
            self.reserved_operation_count = 0;
            self.reserved_payload_bytes = 0;
            self.appended_payload_bytes = 0;
        }
        pub fn checkpoint(self: *Self) !void {
            if (self.read_only) return error.ReadOnly;
            const checkpoint_mod = @import("checkpoint.zig");
            if (self.poisoned) return error.WriterPoisoned;
            if (self.active_transaction) return error.TransactionAlreadyActive;
            const generation = std.math.add(u64, self.generation, 1) catch return error.CheckpointGenerationLimit;
            const value = checkpoint_mod.Checkpoint{
                .generation = generation,
                .last_sequence = self.next_sequence - 1,
                .committed_transactions = self.committed_transactions,
                .committed_operations = self.committed_operations,
                .log_digest = self.previous_digest,
            };
            const path = try self.allocator.print("{s}/state/checkpoint-{d}.bin", .{ self.root, generation % 2 });
            defer self.allocator.free(path);
            const bytes = checkpoint_mod.encode(value);
            try self.backend.atomicWrite(path, &bytes);
            self.generation = generation;
            self.checkpoint_valid = true;
            self.checkpoint_sequence = value.last_sequence;
            self.checkpoint_transactions = value.committed_transactions;
            self.checkpoint_operations = value.committed_operations;
            self.checkpoint_digest = value.log_digest;
        }
    };
}

test "multi-segment log commits replay after reopen and crash" {
    const backend_mod = @import("backend.zig");
    const a = std.testing.allocator;
    var backend = backend_mod.MemoryFault.init(a);
    defer backend.deinit();
    backend.max_write_size = 3;
    const TestLog = LogStore(*backend_mod.MemoryFault, 768);
    {
        var log = try TestLog.init(a, &backend, "test-store");
        const id1: [16]u8 = @splat(1);
        try log.beginReserved(id1, "first transaction payload - enough bytes to exercise segment boundaries".len);
        try log.operation("first transaction payload - enough bytes to exercise segment boundaries");
        try log.commit();
        const id2: [16]u8 = @splat(2);
        try log.beginReserved(id2, "second transaction payload - enough bytes to exercise segment boundaries".len);
        try log.operation("second transaction payload - enough bytes to exercise segment boundaries");
        try log.commit();
        try log.checkpoint();
        log.deinit();
    }
    try backend.crash();
    {
        var reopened = try TestLog.init(a, &backend, "test-store");
        const Context = struct {
            count: usize = 0,
            pub fn apply(self: *@This(), _: [16]u8, _: []const u8) !void {
                self.count += 1;
            }
        };
        var ctx: Context = .{};
        const summary = try reopened.replay(&ctx, Context.apply);
        try std.testing.expectEqual(@as(u64, 2), summary.committed_transactions);
        try std.testing.expectEqual(@as(usize, 2), ctx.count);
        try std.testing.expect(reopened.segment_number >= 2);
        try std.testing.expect(reopened.checkpoint_valid);
        reopened.deinit();
    }
}

test "fault injected sync failure does not report a durable commit" {
    const backend_mod = @import("backend.zig");
    const a = std.testing.allocator;
    var backend = backend_mod.MemoryFault.init(a);
    defer backend.deinit();
    const TestLog = LogStore(*backend_mod.MemoryFault, segment_limit);
    var log = try TestLog.init(a, &backend, "fault-store");
    defer log.deinit();
    backend.fail_sync = true;
    try log.beginReserved(@splat(3), "not durable".len);
    try log.operation("not durable");
    try std.testing.expectError(error.InjectedSyncFailure, log.commit());
    try std.testing.expect(log.poisoned);
}

test "recovery truncates a complete but uncommitted transaction before new writes" {
    const backend_mod = @import("backend.zig");
    const a = std.testing.allocator;
    var backend = backend_mod.MemoryFault.init(a);
    defer backend.deinit();
    const TestLog = LogStore(*backend_mod.MemoryFault, segment_limit);
    {
        var log = try TestLog.init(a, &backend, "incomplete-store");
        try log.beginReserved(@splat(7), "abandoned".len);
        try log.operation("abandoned");
        // Model bytes reaching the device cache although no commit was written.
        try backend.sync(log.current_path);
        log.deinit();
    }
    try backend.crash();
    {
        var recovered = try TestLog.init(a, &backend, "incomplete-store");
        const Context = struct {
            count: usize = 0,
            pub fn apply(self: *@This(), _: [16]u8, _: []const u8) !void {
                self.count += 1;
            }
        };
        var ctx: Context = .{};
        const summary = try recovered.replay(&ctx, Context.apply);
        try std.testing.expectEqual(@as(u64, 0), summary.committed_transactions);
        try std.testing.expectEqual(@as(usize, 0), ctx.count);
        try recovered.beginReserved(@splat(8), "survivor".len);
        try recovered.operation("survivor");
        try recovered.commit();
        recovered.deinit();
    }
    try backend.crash();
    {
        var reopened = try TestLog.init(a, &backend, "incomplete-store");
        const Context = struct {
            count: usize = 0,
            pub fn apply(self: *@This(), _: [16]u8, _: []const u8) !void {
                self.count += 1;
            }
        };
        var ctx: Context = .{};
        const summary = try reopened.replay(&ctx, Context.apply);
        try std.testing.expectEqual(@as(u64, 1), summary.committed_transactions);
        try std.testing.expectEqual(@as(usize, 1), ctx.count);
        reopened.deinit();
    }
}

test "write failure injected beneath LogStore poisons writer" {
    const backend_mod = @import("backend.zig");
    const a = std.testing.allocator;
    var backend = backend_mod.MemoryFault.init(a);
    defer backend.deinit();
    const TestLog = LogStore(*backend_mod.MemoryFault, segment_limit);
    var log = try TestLog.init(a, &backend, "write-fault-store");
    defer log.deinit();
    backend.fail_after_bytes = 10;
    try std.testing.expectError(error.InjectedWriteFailure, log.beginReserved(@splat(4), "failure".len));
    try std.testing.expect(log.poisoned);
}

test "every transaction write cut preserves the previous durable commit" {
    const backend_mod = @import("backend.zig");
    const a = std.testing.allocator;
    const TestLog = LogStore(*backend_mod.MemoryFault, segment_limit);
    const Context = struct {
        count: usize = 0,
        pub fn apply(self: *@This(), _: [16]u8, payload: []const u8) !void {
            try std.testing.expectEqualStrings("baseline", payload);
            self.count += 1;
        }
        fn attempt(writer: *TestLog) !void {
            try writer.beginReserved(@splat(2), "candidate".len);
            try writer.operation("candidate");
            try writer.commit();
        }
    };
    const footprint = 3 * format.header_size + 32 + "candidate".len + 56;
    for (0..footprint) |cut| {
        var backend = backend_mod.MemoryFault.init(a);
        defer backend.deinit();
        {
            var log = try TestLog.init(a, &backend, "cut-store");
            defer log.deinit();
            try log.beginReserved(@splat(1), "baseline".len);
            try log.operation("baseline");
            try log.commit();
            backend.fail_after_bytes = backend.written + cut;
            try std.testing.expectError(error.InjectedWriteFailure, Context.attempt(&log));
        }
        try backend.crash();
        backend.fail_after_bytes = null;
        var reopened = try TestLog.init(a, &backend, "cut-store");
        defer reopened.deinit();
        var ctx: Context = .{};
        const summary = try reopened.replay(&ctx, Context.apply);
        try std.testing.expectEqual(@as(u64, 1), summary.committed_transactions);
        try std.testing.expectEqual(@as(usize, 1), ctx.count);
    }
}

test "validated checkpoint restores prefix and replays only committed suffix" {
    const backend_mod = @import("backend.zig");
    const a = std.testing.allocator;
    var backend = backend_mod.MemoryFault.init(a);
    defer backend.deinit();
    const TestLog = LogStore(*backend_mod.MemoryFault, segment_limit);
    {
        var log = try TestLog.init(a, &backend, "incremental-store");
        try log.beginReserved(@splat(11), "prefix".len);
        try log.operation("prefix");
        try log.commit();
        try log.checkpoint();
        try log.beginReserved(@splat(12), "suffix".len);
        try log.operation("suffix");
        try log.commit();
        log.deinit();
    }
    try backend.crash();
    {
        var reopened = try TestLog.init(a, &backend, "incremental-store");
        try std.testing.expect(reopened.checkpoint_valid);
        const Context = struct {
            count: usize = 0,
            pub fn apply(self: *@This(), _: [16]u8, payload: []const u8) !void {
                try std.testing.expectEqualStrings("suffix", payload);
                self.count += 1;
            }
        };
        var context: Context = .{};
        const summary = try reopened.replayAfterCheckpoint(&context, Context.apply);
        try std.testing.expectEqual(@as(u64, 2), summary.committed_transactions);
        try std.testing.expectEqual(@as(u64, 2), summary.committed_operations);
        try std.testing.expectEqual(@as(usize, 1), context.count);
        reopened.deinit();
    }
}

test "seeded fault matrix preserves committed prefix across reopen" {
    const backend_mod = @import("backend.zig");
    const a = std.testing.allocator;
    const TestLog = LogStore(*backend_mod.MemoryFault, segment_limit);
    const footprint = 3 * format.header_size + 32 + "seeded-candidate".len + 56;
    for (0..64) |seed| {
        {
            var backend = backend_mod.MemoryFault.init(a);
            defer backend.deinit();
            {
                var log = try TestLog.init(a, &backend, "seeded-matrix");
                try log.beginReserved(@splat(31), "stable".len);
                try log.operation("stable");
                try log.commit();
                backend.setSeededWriteFailure(seed, footprint);
                const result = log.beginReserved(@splat(32), "seeded-candidate".len);
                if (result) |_| {
                    const op_result = log.operation("seeded-candidate");
                    if (op_result) |_| {
                        _ = log.commit() catch {};
                    } else |_| {}
                } else |_| {}
                log.deinit();
            }
            try backend.crash();
            backend.clearFaults();
            var reopened = try TestLog.init(a, &backend, "seeded-matrix");
            const Context = struct {
                count: usize = 0,
                pub fn apply(self: *@This(), _: [16]u8, payload: []const u8) !void {
                    try std.testing.expectEqualStrings("stable", payload);
                    self.count += 1;
                }
            };
            var context: Context = .{};
            const summary = try reopened.replay(&context, Context.apply);
            try std.testing.expectEqual(@as(u64, 1), summary.committed_transactions);
            try std.testing.expectEqual(@as(usize, 1), context.count);
            reopened.deinit();
        }
    }
}

test "bounded batch transaction commits multiple operations atomically" {
    const backend_mod = @import("backend.zig");
    const a = std.testing.allocator;
    var backend = backend_mod.MemoryFault.init(a);
    defer backend.deinit();
    const TestLog = LogStore(*backend_mod.MemoryFault, segment_limit);
    const operations = [_][]const u8{ "object-a", "object-b", "revision-a" };
    {
        var log = try TestLog.init(a, &backend, "batch-store");
        try log.commitBatch(@splat(0x44), &operations);
        try std.testing.expectEqual(@as(u64, 1), log.committed_transactions);
        try std.testing.expectEqual(@as(u64, 3), log.committed_operations);
        log.deinit();
    }
    try backend.crash();
    {
        var reopened = try TestLog.init(a, &backend, "batch-store");
        const Context = struct {
            count: usize = 0,
            pub fn apply(self: *@This(), _: [16]u8, payload: []const u8) !void {
                const expected = [_][]const u8{ "object-a", "object-b", "revision-a" };
                try std.testing.expectEqualStrings(expected[self.count], payload);
                self.count += 1;
            }
        };
        var context: Context = .{};
        const summary = try reopened.replay(&context, Context.apply);
        try std.testing.expectEqual(@as(u64, 1), summary.committed_transactions);
        try std.testing.expectEqual(@as(u64, 3), summary.committed_operations);
        try std.testing.expectEqual(@as(usize, 3), context.count);
        reopened.deinit();
    }
}

test "batch reservation rejects missing and excess operations" {
    const backend_mod = @import("backend.zig");
    const a = std.testing.allocator;
    var backend = backend_mod.MemoryFault.init(a);
    defer backend.deinit();
    const TestLog = LogStore(*backend_mod.MemoryFault, segment_limit);
    var log = try TestLog.init(a, &backend, "batch-reservation-store");
    defer log.deinit();

    try log.beginReservedBatch(@splat(0x51), 2, 6);
    try log.operation("one");
    try std.testing.expectError(error.TransactionReservationIncomplete, log.commit());
    log.abort();
    try std.testing.expect(log.poisoned);

    var clean_backend = backend_mod.MemoryFault.init(a);
    defer clean_backend.deinit();
    var clean_log = try TestLog.init(a, &clean_backend, "batch-excess-store");
    defer clean_log.deinit();
    try clean_log.beginReservedBatch(@splat(0x52), 1, 3);
    try clean_log.operation("one");
    try std.testing.expectError(error.TransactionReservationExceeded, clean_log.operation("two"));
    clean_log.abort();
}

test "directory sync failure during segment creation fails closed" {
    const backend_mod = @import("backend.zig");
    const a = std.testing.allocator;
    var backend = backend_mod.MemoryFault.init(a);
    defer backend.deinit();
    backend.fail_directory_sync = true;
    const TestLog = LogStore(*backend_mod.MemoryFault, segment_limit);
    try std.testing.expectError(error.InjectedDirectorySyncFailure, TestLog.init(a, &backend, "dirsync-create-store"));
}

test "directory sync failure during rotation poisons writer" {
    const backend_mod = @import("backend.zig");
    const a = std.testing.allocator;
    var backend = backend_mod.MemoryFault.init(a);
    defer backend.deinit();
    const TestLog = LogStore(*backend_mod.MemoryFault, 768);
    var log = try TestLog.init(a, &backend, "dirsync-rotate-store");
    defer log.deinit();
    const payload: [180]u8 = @splat('a');
    try log.beginReserved(@splat(0x71), payload.len);
    try log.operation(&payload);
    try log.commit();
    backend.fail_directory_sync = true;
    try std.testing.expectError(error.InjectedDirectorySyncFailure, log.beginReserved(@splat(0x72), payload.len));
    try std.testing.expect(log.poisoned);
}

test "segment enumeration rejects distant missing segment" {
    const a = std.testing.allocator;
    const B = @import("backend.zig").MemoryFault;
    var backend = B.init(a);
    defer backend.deinit();
    try backend.create("gap/segments/segment-00000004.log");
    try std.testing.expectError(error.SegmentSequenceGap, LogStore(*B, segment_limit).init(a, &backend, "gap"));
}

test "invalid newest checkpoint falls back to older committed anchor" {
    const a = std.testing.allocator;
    const B = @import("backend.zig").MemoryFault;
    const CP = @import("checkpoint.zig");
    var backend = B.init(a);
    defer backend.deinit();
    const T = LogStore(*B, segment_limit);
    {
        var log = try T.init(a, &backend, "checkpoint-fallback");
        defer log.deinit();
        try log.beginReserved(@splat(1), 3);
        try log.operation("one");
        try log.commit();
        try log.checkpoint();
        const invalid = CP.Checkpoint{
            .generation = 2,
            .last_sequence = 0,
            .committed_transactions = 1,
            .committed_operations = 0,
            .log_digest = segment.zero_digest,
        };
        const bytes = CP.encode(invalid);
        try backend.atomicWrite("checkpoint-fallback/state/checkpoint-0.bin", &bytes);
    }
    var reopened = try T.init(a, &backend, "checkpoint-fallback");
    defer reopened.deinit();
    try std.testing.expect(reopened.checkpoint_valid);
    try std.testing.expectEqual(@as(u64, 1), reopened.generation);
}

test "failed checkpoint publication preserves generation and retry slot" {
    const a = std.testing.allocator;
    const backend_mod = @import("backend.zig");
    var backend = backend_mod.MemoryFault.init(a);
    defer backend.deinit();
    const TestLog = LogStore(*backend_mod.MemoryFault, segment_limit);
    var log = try TestLog.init(a, &backend, "checkpoint-retry");
    defer log.deinit();
    try log.commitBatch(@splat(1), &.{"first"});
    try log.checkpoint();
    const generation = log.generation;
    const sequence = log.checkpoint_sequence;
    try log.commitBatch(@splat(2), &.{"second"});
    backend.fail_rename = true;
    try std.testing.expectError(error.InjectedRenameFailure, log.checkpoint());
    try std.testing.expectEqual(generation, log.generation);
    try std.testing.expectEqual(sequence, log.checkpoint_sequence);
    backend.fail_rename = false;
    try log.checkpoint();
    try std.testing.expectEqual(generation + 1, log.generation);
    try std.testing.expectEqual(log.next_sequence - 1, log.checkpoint_sequence);
}

test "checkpoint rename after effect does not advance in-memory generation" {
    const a = std.testing.allocator;
    const backend_mod = @import("backend.zig");
    var backend = backend_mod.MemoryFault.init(a);
    defer backend.deinit();
    const TestLog = LogStore(*backend_mod.MemoryFault, segment_limit);
    var log = try TestLog.init(a, &backend, "checkpoint-uncertain");
    defer log.deinit();
    try log.commitBatch(@splat(1), &.{"first"});
    try log.checkpoint();
    const generation = log.generation;
    try log.commitBatch(@splat(2), &.{"second"});
    backend.fail_rename_after_effect = true;
    try std.testing.expectError(error.InjectedRenameFailure, log.checkpoint());
    try std.testing.expectEqual(generation, log.generation);
    backend.fail_rename_after_effect = false;
    try log.checkpoint();
    try std.testing.expectEqual(generation + 1, log.generation);
}

test "checkpoint suffix selection uses the first sequence after the anchor" {
    const records = [_]segment.RecordView{
        .{ .header = .{ .record_type = .blob, .sequence = 3, .payload_length = 0, .checksum = 0 }, .payload = "", .digest = @splat(0), .offset = 0 },
        .{ .header = .{ .record_type = .blob, .sequence = 7, .payload_length = 0, .checksum = 0 }, .payload = "", .digest = @splat(0), .offset = 0 },
        .{ .header = .{ .record_type = .blob, .sequence = 11, .payload_length = 0, .checksum = 0 }, .payload = "", .digest = @splat(0), .offset = 0 },
    };
    try std.testing.expectEqual(@as(usize, 0), firstRecordAtOrAfter(&records, 1));
    try std.testing.expectEqual(@as(usize, 1), firstRecordAtOrAfter(&records, 3));
    try std.testing.expectEqual(@as(usize, 2), firstRecordAtOrAfter(&records, 7));
    try std.testing.expectEqual(@as(usize, 3), firstRecordAtOrAfter(&records, 99));
}
