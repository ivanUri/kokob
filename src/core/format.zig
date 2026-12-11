const std = @import("std");

pub const magic = "KOBR";
pub const format_version: u16 = 1;
pub const header_size: usize = 32;
pub const max_record_payload: u64 = 64 * 1024 * 1024;

pub const RecordType = enum(u16) {
    transaction_begin = 1,
    blob = 2,
    object_revision = 3,
    snapshot = 4,
    tag_update = 5,
    transaction_commit = 6,
};

pub const Header = struct {
    record_type: RecordType,
    flags: u32 = 0,
    sequence: u64,
    payload_length: u64,
    checksum: u32,
};

pub const DecodeError = error{
    TruncatedHeader,
    InvalidMagic,
    UnsupportedVersion,
    InvalidRecordType,
    PayloadTooLarge,
    TruncatedPayload,
    ChecksumMismatch,
};

/// CRC32 is for accidental-corruption detection, not cryptographic identity.
/// Content identity is handled separately by the digest module.
pub fn checksum(bytes: []const u8) u32 {
    return std.hash.Crc32.hash(bytes);
}

pub fn encodeHeader(header: Header) [header_size]u8 {
    var out: [header_size]u8 = @splat(0);
    @memcpy(out[0..4], magic);
    std.mem.writeInt(u16, out[4..6], format_version, .little);
    std.mem.writeInt(u16, out[6..8], @intFromEnum(header.record_type), .little);
    std.mem.writeInt(u32, out[8..12], header.flags, .little);
    std.mem.writeInt(u64, out[12..20], header.sequence, .little);
    std.mem.writeInt(u64, out[20..28], header.payload_length, .little);
    std.mem.writeInt(u32, out[28..32], header.checksum, .little);
    return out;
}

pub fn decodeHeader(bytes: []const u8) DecodeError!Header {
    if (bytes.len < header_size) return error.TruncatedHeader;
    if (!std.mem.eql(u8, bytes[0..4], magic)) return error.InvalidMagic;

    const version = std.mem.readInt(u16, bytes[4..6], .little);
    if (version != format_version) return error.UnsupportedVersion;

    const raw_type = std.mem.readInt(u16, bytes[6..8], .little);
    const record_type: RecordType = switch (raw_type) {
        1 => .transaction_begin,
        2 => .blob,
        3 => .object_revision,
        4 => .snapshot,
        5 => .tag_update,
        6 => .transaction_commit,
        else => return error.InvalidRecordType,
    };
    const payload_length = std.mem.readInt(u64, bytes[20..28], .little);
    if (payload_length > max_record_payload) return error.PayloadTooLarge;

    return .{
        .record_type = record_type,
        .flags = std.mem.readInt(u32, bytes[8..12], .little),
        .sequence = std.mem.readInt(u64, bytes[12..20], .little),
        .payload_length = payload_length,
        .checksum = std.mem.readInt(u32, bytes[28..32], .little),
    };
}

pub fn validatePayload(header: Header, payload: []const u8) DecodeError!void {
    if (header.payload_length > max_record_payload) return error.PayloadTooLarge;
    if (payload.len < header.payload_length) return error.TruncatedPayload;
    if (payload.len != header.payload_length) return error.TruncatedPayload;
    if (checksum(payload) != header.checksum) return error.ChecksumMismatch;
}

test "record header round trip" {
    const payload = "kokob-record";
    const original: Header = .{
        .record_type = .blob,
        .flags = 3,
        .sequence = 42,
        .payload_length = payload.len,
        .checksum = checksum(payload),
    };
    const bytes = encodeHeader(original);
    const decoded = try decodeHeader(&bytes);
    try std.testing.expectEqual(original.record_type, decoded.record_type);
    try std.testing.expectEqual(original.flags, decoded.flags);
    try std.testing.expectEqual(original.sequence, decoded.sequence);
    try std.testing.expectEqual(original.payload_length, decoded.payload_length);
    try validatePayload(decoded, payload);
}

test "reject invalid magic and checksum" {
    var bytes = encodeHeader(.{
        .record_type = .blob,
        .sequence = 1,
        .payload_length = 1,
        .checksum = checksum("x"),
    });
    bytes[0] = 'X';
    try std.testing.expectError(error.InvalidMagic, decodeHeader(&bytes));

    const header = Header{
        .record_type = .blob,
        .sequence = 1,
        .payload_length = 1,
        .checksum = checksum("x"),
    };
    try std.testing.expectError(error.ChecksumMismatch, validatePayload(header, "y"));
}
