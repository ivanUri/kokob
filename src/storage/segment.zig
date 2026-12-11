const std = @import("std");
const format = @import("../core/format.zig");

pub const max_segment_bytes: u64 = 64 * 1024 * 1024;
pub const footer_magic = "KOBF";
pub const footer_payload_size = 60;
pub const zero_digest: [format.digest_size]u8 = @splat(0);

pub const Writer = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    file: std.Io.File,
    path: []const u8,
    first_sequence: u64 = 0,
    last_sequence: u64 = 0,
    record_count: u64 = 0,
    previous_digest: [format.digest_size]u8 = zero_digest,
    sealed: bool = false,
    poisoned: bool = false,

    pub fn open(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !Writer {
        const file = try std.Io.Dir.cwd().createFile(io, path, .{ .read = true, .truncate = false, .exclusive = true, .lock = .exclusive });
        return .{ .allocator = allocator, .io = io, .file = file, .path = try allocator.dupe(u8, path) };
    }
    pub fn deinit(self: *Writer) void {
        self.file.close(self.io);
        self.allocator.free(self.path);
    }
    pub fn append(self: *Writer, record_type: format.RecordType, payload: []const u8) ![format.digest_size]u8 {
        if (self.sealed) return error.SegmentSealed;
        if (self.poisoned) return error.WriterPoisoned;
        if (record_type == .segment_footer) return error.InvalidRecordType;
        const seq = if (self.record_count == 0) @as(u64, 1) else self.last_sequence + 1;
        const bytes = try format.encodeFrame(self.allocator, record_type, 0, seq, self.previous_digest, payload);
        defer self.allocator.free(bytes);
        const stat = try self.file.stat(self.io);
        if (stat.size + bytes.len > max_segment_bytes) return error.SegmentTooLarge;
        self.file.writePositionalAll(self.io, bytes, stat.size) catch |err| {
            self.poisoned = true;
            return err;
        };
        const digest = format.frameDigest(bytes[0..format.header_size], payload);
        if (self.record_count == 0) self.first_sequence = seq;
        self.last_sequence = seq;
        self.record_count += 1;
        self.previous_digest = digest;
        return digest;
    }
    pub fn seal(self: *Writer) !void {
        if (self.sealed) return error.SegmentSealed;
        if (self.poisoned) return error.WriterPoisoned;
        var payload: [footer_payload_size]u8 = @splat(0);
        @memcpy(payload[0..4], footer_magic);
        std.mem.writeInt(u64, payload[4..12], self.first_sequence, .little);
        std.mem.writeInt(u64, payload[12..20], self.last_sequence, .little);
        std.mem.writeInt(u64, payload[20..28], self.record_count, .little);
        @memcpy(payload[28..60], &self.previous_digest);
        const seq = if (self.record_count == 0) @as(u64, 1) else self.last_sequence + 1;
        const bytes = try format.encodeFrame(self.allocator, .segment_footer, 0, seq, self.previous_digest, &payload);
        defer self.allocator.free(bytes);
        const stat = try self.file.stat(self.io);
        if (stat.size + bytes.len > max_segment_bytes) return error.SegmentTooLarge;
        self.file.writePositionalAll(self.io, bytes, stat.size) catch |err| {
            self.poisoned = true;
            return err;
        };
        try self.file.sync(self.io);
        self.sealed = true;
    }
    pub fn sync(self: *Writer) !void {
        try self.file.sync(self.io);
    }
};

pub const RecordView = struct { header: format.Header, payload: []const u8, digest: [format.digest_size]u8, offset: usize };
pub const Scan = struct {
    bytes: []u8,
    records: []RecordView,
    sealed: bool,
    first_sequence: u64,
    last_sequence: u64,
    record_count: u64,
    last_digest: [format.digest_size]u8,
    next_sequence: u64,
    valid_length: usize,
    pub fn deinit(self: *const Scan, allocator: std.mem.Allocator) void {
        allocator.free(self.records);
        allocator.free(self.bytes);
    }
};

pub fn scanBytes(allocator: std.mem.Allocator, bytes: []u8, allow_torn_tail: bool) !Scan {
    return scanBytesFrom(allocator, bytes, allow_torn_tail, 1, zero_digest);
}

pub fn scanBytesFrom(allocator: std.mem.Allocator, bytes: []u8, allow_torn_tail: bool, initial_sequence: u64, initial_digest: [format.digest_size]u8) !Scan {
    var records: std.ArrayList(RecordView) = .empty;
    errdefer records.deinit(allocator);
    var offset: usize = 0;
    var expected: u64 = initial_sequence;
    var previous = initial_digest;
    var sealed = false;
    var first: u64 = 0;
    var last: u64 = 0;
    var count: u64 = 0;
    while (offset < bytes.len) {
        if (sealed) return error.TrailingData;
        if (bytes.len - offset < format.header_size) {
            if (allow_torn_tail) break;
            return error.TruncatedSegment;
        }
        const header = try format.decodeHeader(bytes[offset..]);
        const payload_len: usize = @intCast(header.payload_length);
        const total = format.header_size + payload_len;
        if (bytes.len - offset < total) {
            if (allow_torn_tail) break;
            return error.TruncatedSegment;
        }
        const frame = try format.decodeFrame(bytes[offset .. offset + total], expected, previous);
        if (frame.header.record_type == .segment_footer) {
            if (frame.payload.len != footer_payload_size or !std.mem.eql(u8, frame.payload[0..4], footer_magic)) return error.InvalidFooter;
            if (std.mem.readInt(u64, frame.payload[4..12], .little) != first or
                std.mem.readInt(u64, frame.payload[12..20], .little) != last or
                std.mem.readInt(u64, frame.payload[20..28], .little) != count or
                !std.mem.eql(u8, frame.payload[28..60], &previous)) return error.InvalidFooter;
            sealed = true;
        } else {
            if (count == 0) first = frame.header.sequence;
            last = frame.header.sequence;
            count += 1;
        }
        try records.append(allocator, .{ .header = frame.header, .payload = frame.payload, .digest = frame.digest, .offset = offset });
        previous = frame.digest;
        expected += 1;
        offset += total;
    }
    if (offset != bytes.len and !allow_torn_tail) return error.TrailingData;
    const last_digest = if (records.items.len == 0) initial_digest else records.items[records.items.len - 1].digest;
    return .{
        .bytes = bytes, .records = try records.toOwnedSlice(allocator), .sealed = sealed,
        .first_sequence = first, .last_sequence = last, .record_count = count, .last_digest = last_digest,
        .next_sequence = expected, .valid_length = offset,
    };
}

pub fn readAll(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !Scan {
    const file = try std.Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    const stat = try file.stat(io);
    if (stat.size > max_segment_bytes) return error.SegmentTooLarge;
    const bytes = try allocator.alloc(u8, @intCast(stat.size));
    errdefer allocator.free(bytes);
    const n = try file.readPositionalAll(io, bytes, 0);
    if (n != bytes.len) return error.ShortRead;
    return scanBytes(allocator, bytes, false);
}

test "scan validates a record frame" {
    const a = std.testing.allocator;
    const encoded = try format.encodeFrame(a, .blob, 0, 1, zero_digest, "record");
    defer a.free(encoded);
    const owned = try a.dupe(u8, encoded);
    const scan = try scanBytes(a, owned, false);
    defer scan.deinit(a);
    try std.testing.expectEqual(@as(u64, 1), scan.record_count);
    try std.testing.expectEqualStrings("record", scan.records[0].payload);
}


test "sealed segment footer binds record range and previous digest" {
    const a = std.testing.allocator;
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(a);
    const payload = "entry";
    const frame = try format.encodeFrame(a, .blob, 0, 1, zero_digest, payload);
    defer a.free(frame);
    try bytes.appendSlice(a, frame);
    const prior = format.frameDigest(frame[0..format.header_size], payload);
    var footer: [footer_payload_size]u8 = @splat(0);
    @memcpy(footer[0..4], footer_magic);
    std.mem.writeInt(u64, footer[4..12], 1, .little);
    std.mem.writeInt(u64, footer[12..20], 1, .little);
    std.mem.writeInt(u64, footer[20..28], 1, .little);
    @memcpy(footer[28..60], &prior);
    const footer_frame = try format.encodeFrame(a, .segment_footer, 0, 2, prior, &footer);
    defer a.free(footer_frame);
    try bytes.appendSlice(a, footer_frame);
    const scan_bytes = try a.dupe(u8, bytes.items);
    const scan = try scanBytes(a, scan_bytes, false);
    defer scan.deinit(a);
    try std.testing.expect(scan.sealed);
    try std.testing.expectEqual(@as(u64, 1), scan.record_count);
}

test "empty segment preserves incoming chain anchor" {
    const a = std.testing.allocator;
    const anchor: [format.digest_size]u8 = @splat(42);
    const scan = try scanBytesFrom(a, try a.alloc(u8, 0), false, 19, anchor);
    defer scan.deinit(a);
    try std.testing.expectEqual(anchor, scan.last_digest);
    try std.testing.expectEqual(@as(u64, 19), scan.next_sequence);
}
