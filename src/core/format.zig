const std = @import("std");

pub const magic = "KOBR";
pub const format_version: u16 = 2;
pub const header_size: usize = 64;
pub const max_record_payload: u64 = 64 * 1024 * 1024;
pub const digest_size: usize = 32;

pub const RecordType = enum(u16) {
    transaction_begin = 1,
    blob = 2,
    object_revision = 3,
    snapshot = 4,
    tag_update = 5,
    transaction_commit = 6,
    segment_footer = 7,
    transaction_operation = 8,
};

pub const Header = struct {
    record_type: RecordType,
    flags: u32 = 0,
    sequence: u64,
    payload_length: u64,
    checksum: u32,
    previous_digest: [digest_size]u8 = @splat(0),
};

pub const DecodeError = error{
    TruncatedHeader,
    InvalidMagic,
    UnsupportedVersion,
    InvalidRecordType,
    PayloadTooLarge,
    TruncatedPayload,
    ChecksumMismatch,
    SequenceMismatch,
    HashChainMismatch,
};

pub const Frame = struct {
    header: Header,
    payload: []const u8,
    digest: [digest_size]u8,
    encoded_length: usize,
};

pub fn checksum(bytes: []const u8) u32 {
    return std.hash.Crc32.hash(bytes);
}

/// CRC32 detects accidental payload corruption; it is not content identity.
pub fn encodeHeader(header: Header) [header_size]u8 {
    var out: [header_size]u8 = @splat(0);
    @memcpy(out[0..4], magic);
    std.mem.writeInt(u16, out[4..6], format_version, .little);
    std.mem.writeInt(u16, out[6..8], @intFromEnum(header.record_type), .little);
    std.mem.writeInt(u32, out[8..12], header.flags, .little);
    std.mem.writeInt(u64, out[12..20], header.sequence, .little);
    std.mem.writeInt(u64, out[20..28], header.payload_length, .little);
    std.mem.writeInt(u32, out[28..32], header.checksum, .little);
    @memcpy(out[32..64], &header.previous_digest);
    return out;
}

pub fn decodeHeader(bytes: []const u8) DecodeError!Header {
    if (bytes.len < header_size) return error.TruncatedHeader;
    if (!std.mem.eql(u8, bytes[0..4], magic)) return error.InvalidMagic;
    if (std.mem.readInt(u16, bytes[4..6], .little) != format_version) return error.UnsupportedVersion;

    const raw_type = std.mem.readInt(u16, bytes[6..8], .little);
    const record_type: RecordType = switch (raw_type) {
        1 => .transaction_begin,
        2 => .blob,
        3 => .object_revision,
        4 => .snapshot,
        5 => .tag_update,
        6 => .transaction_commit,
        7 => .segment_footer,
        8 => .transaction_operation,
        else => return error.InvalidRecordType,
    };
    const payload_length = std.mem.readInt(u64, bytes[20..28], .little);
    if (payload_length > max_record_payload) return error.PayloadTooLarge;

    var previous_digest: [digest_size]u8 = undefined;
    @memcpy(&previous_digest, bytes[32..64]);
    return .{
        .record_type = record_type,
        .flags = std.mem.readInt(u32, bytes[8..12], .little),
        .sequence = std.mem.readInt(u64, bytes[12..20], .little),
        .payload_length = payload_length,
        .checksum = std.mem.readInt(u32, bytes[28..32], .little),
        .previous_digest = previous_digest,
    };
}

pub fn validatePayload(header: Header, payload: []const u8) DecodeError!void {
    if (header.payload_length > max_record_payload) return error.PayloadTooLarge;
    if (payload.len != header.payload_length) return error.TruncatedPayload;
    if (checksum(payload) != header.checksum) return error.ChecksumMismatch;
}

pub fn frameDigest(header_bytes: []const u8, payload: []const u8) [digest_size]u8 {
    var digest: [digest_size]u8 = undefined;
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    hasher.update(header_bytes);
    hasher.update(payload);
    hasher.final(&digest);
    return digest;
}

/// Encodes one complete record. The caller owns and must free the returned bytes.
pub fn encodeFrame(
    allocator: std.mem.Allocator,
    record_type: RecordType,
    flags: u32,
    sequence: u64,
    previous_digest: [digest_size]u8,
    payload: []const u8,
) ![]u8 {
    if (payload.len > max_record_payload) return error.PayloadTooLarge;
    const header = Header{
        .record_type = record_type,
        .flags = flags,
        .sequence = sequence,
        .payload_length = payload.len,
        .checksum = checksum(payload),
        .previous_digest = previous_digest,
    };
    const header_bytes = encodeHeader(header);
    const total = header_size + payload.len;
    const out = try allocator.alloc(u8, total);
    @memcpy(out[0..header_size], &header_bytes);
    @memcpy(out[header_size..], payload);
    return out;
}

/// Decodes a record at the beginning of bytes and verifies its sequence and hash-chain link.
pub fn decodeFrame(
    bytes: []const u8,
    expected_sequence: u64,
    expected_previous_digest: [digest_size]u8,
) DecodeError!Frame {
    const header = try decodeHeader(bytes);
    if (header.sequence != expected_sequence) return error.SequenceMismatch;
    if (!std.mem.eql(u8, &header.previous_digest, &expected_previous_digest)) return error.HashChainMismatch;

    const payload_len: usize = @intCast(header.payload_length);
    if (bytes.len < header_size + payload_len) return error.TruncatedPayload;
    const payload = bytes[header_size .. header_size + payload_len];
    try validatePayload(header, payload);
    return .{
        .header = header,
        .payload = payload,
        .digest = frameDigest(bytes[0..header_size], payload),
        .encoded_length = header_size + payload_len,
    };
}

test "version 2 frame round trip and hash chain" {
    const allocator = std.testing.allocator;
    const zero: [digest_size]u8 = @splat(0);
    const encoded = try encodeFrame(allocator, .blob, 3, 1, zero, "kokob-record");
    defer allocator.free(encoded);

    const decoded = try decodeFrame(encoded, 1, zero);
    try std.testing.expectEqual(RecordType.blob, decoded.header.record_type);
    try std.testing.expectEqual(@as(u32, 3), decoded.header.flags);
    try std.testing.expectEqualStrings("kokob-record", decoded.payload);
    try std.testing.expectEqual(@as(usize, header_size + 12), decoded.encoded_length);

    const second = try encodeFrame(allocator, .snapshot, 0, 2, decoded.digest, "snap");
    defer allocator.free(second);
    const decoded_second = try decodeFrame(second, 2, decoded.digest);
    try std.testing.expectEqual(RecordType.snapshot, decoded_second.header.record_type);
}

test "reject corrupt frames and invalid chain links" {
    const allocator = std.testing.allocator;
    const zero: [digest_size]u8 = @splat(0);
    const encoded = try encodeFrame(allocator, .blob, 0, 1, zero, "payload");
    defer allocator.free(encoded);

    var corrupt = try allocator.dupe(u8, encoded);
    defer allocator.free(corrupt);
    corrupt[header_size] ^= 0xff;
    try std.testing.expectError(error.ChecksumMismatch, decodeFrame(corrupt, 1, zero));

    const wrong_link: [digest_size]u8 = @splat(1);
    try std.testing.expectError(error.HashChainMismatch, decodeFrame(encoded, 1, wrong_link));
    try std.testing.expectError(error.SequenceMismatch, decodeFrame(encoded, 2, zero));
}

test "reject truncated and unsupported records" {
    const allocator = std.testing.allocator;
    const zero: [digest_size]u8 = @splat(0);
    const encoded = try encodeFrame(allocator, .blob, 0, 1, zero, "payload");
    defer allocator.free(encoded);

    try std.testing.expectError(error.TruncatedHeader, decodeHeader(encoded[0..10]));
    try std.testing.expectError(error.TruncatedPayload, decodeFrame(encoded[0 .. encoded.len - 1], 1, zero));

    var bad_version = try allocator.dupe(u8, encoded);
    defer allocator.free(bad_version);
    std.mem.writeInt(u16, bad_version[4..6], 99, .little);
    try std.testing.expectError(error.UnsupportedVersion, decodeFrame(bad_version, 1, zero));
}
