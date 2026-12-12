const std = @import("std");
const codec = @import("compression.zig");
pub const header_size = 48;
pub const compressed_header_size = 52;
pub const seal_header = "KOPS\x01\x00\x00\x00";
pub const seal_size = 40;
pub const Codec = enum(u8) { raw = 0, zstd = 1 };
pub const Header = struct { digest: [32]u8, logical: u32, stored: u32, codec: Codec, size: usize };
pub fn parseHeader(bytes: []const u8) !Header {
    if (bytes.len < header_size) return error.TornPackRecord;
    if (!std.mem.eql(u8, bytes[0..4], "KOPK") or bytes[6] != 0 or bytes[7] != 0) return error.InvalidPackHeader;
    const version = bytes[4];
    const hsize: usize = if (version == 1) header_size else if (version == 2) compressed_header_size else return error.InvalidPackHeader;
    if (bytes.len < hsize) return error.TornPackRecord;
    if (std.mem.readInt(u32, bytes[hsize-4..][0..4], .little) != std.hash.Crc32.hash(bytes[0..hsize-4])) return error.InvalidPackHeader;
    const logical = std.mem.readInt(u32, bytes[8..12], .little);
    const kind: Codec = if (version == 1 and bytes[5] == 0) .raw else if (version == 2 and bytes[5] == 1) .zstd else return error.InvalidPackHeader;
    const stored = if (kind == .raw) logical else std.mem.readInt(u32, bytes[44..48], .little);
    if (logical == 0 or logical > max_chunk or stored == 0 or stored > logical or (kind == .zstd and stored >= logical)) return error.InvalidChunkLength;
    return .{ .digest = bytes[12..44].*, .logical = logical, .stored = stored, .codec = kind, .size = hsize };
}
pub fn encodeWithPolicy(a: std.mem.Allocator, data: []const u8, policy: ?codec.Policy) ![]u8 {
    if (policy) |p| {
        if (try codec.compress(a, data, p)) |compressed| {
            defer a.free(compressed);
            const out = try a.alloc(u8, compressed_header_size + compressed.len);
            @memset(out[0..compressed_header_size], 0);
            @memcpy(out[0..4], "KOPK");
            out[4] = 2;
            out[5] = 1;
            std.mem.writeInt(u32, out[8..12], @intCast(data.len), .little);
            std.crypto.hash.sha2.Sha256.hash(data, out[12..44], .{});
            std.mem.writeInt(u32, out[44..48], @intCast(compressed.len), .little);
            std.mem.writeInt(u32, out[48..52], std.hash.Crc32.hash(out[0..48]), .little);
            @memcpy(out[52..], compressed);
            return out;
        }
    }
    return encode(a, data);
}
/// Decode one complete record into owned logical bytes; never trust stored length alone.
pub fn decodeOwned(a: std.mem.Allocator, bytes: []const u8, offset: usize) ![]u8 {
    if (offset > bytes.len) return error.TornPackRecord;
    const h = try parseHeader(bytes[offset..]);
    if (bytes.len - offset - h.size < h.stored) return error.TornPackRecord;
    const payload = bytes[offset+h.size..][0..h.stored];
    const out = switch (h.codec) { .raw => try a.dupe(u8, payload), .zstd => try codec.decompress(a, payload, h.logical) };
    errdefer a.free(out);
    var actual: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(out, &actual, .{});
    if (!std.mem.eql(u8, &actual, &h.digest)) return error.CorruptChunk;
    return out;
}
pub fn seal(body: []const u8) [seal_size]u8 {
    var footer: [seal_size]u8 = @splat(0);
    @memcpy(footer[0..4], "KOPE");
    std.mem.writeInt(u32, footer[4..8], @intCast(body.len), .little);
    std.crypto.hash.sha2.Sha256.hash(body, footer[8..40], .{});
    return footer;
}
pub const Bounds = struct { start: usize, end: usize };
pub fn bounds(bytes: []const u8) !Bounds {
    if (std.mem.startsWith(u8, bytes, "KOPS")) {
        if (bytes.len < seal_header.len + seal_size or !std.mem.startsWith(u8, bytes, seal_header)) return error.InvalidPackSeal;
        const end = bytes.len - seal_size;
        const expected = seal(bytes[0..end]);
        if (!std.mem.eql(u8, &expected, bytes[end..])) return error.InvalidPackSeal;
        return .{ .start = seal_header.len, .end = end };
    }
    if (bytes.len == 0) return error.InvalidPackHeader;
    return .{ .start = 0, .end = bytes.len };
}
pub const max_chunk = 4 * 1024 * 1024;
pub const Record = struct { digest: [32]u8, data: []const u8, next: usize };

pub fn encode(a: std.mem.Allocator, data: []const u8) ![]u8 {
    if (data.len == 0 or data.len > max_chunk) return error.InvalidChunkLength;
    const out = try a.alloc(u8, header_size + data.len);
    @memset(out[0..header_size], 0);
    @memcpy(out[0..4], "KOPK");
    out[4] = 1;
    std.mem.writeInt(u32, out[8..12], @intCast(data.len), .little);
    std.crypto.hash.sha2.Sha256.hash(data, out[12..44], .{});
    std.mem.writeInt(u32, out[44..48], std.hash.Crc32.hash(out[0..44]), .little);
    @memcpy(out[header_size..], data);
    return out;
}

pub fn decode(bytes: []const u8, offset: usize) !Record {
    if (offset > bytes.len or bytes.len - offset < header_size) return error.TornPackRecord;
    const h = bytes[offset..][0..header_size];
    if (!std.mem.eql(u8, h[0..4], "KOPK") or h[4] != 1 or h[5] != 0 or h[6] != 0 or h[7] != 0) return error.InvalidPackHeader;
    if (std.mem.readInt(u32, h[44..48], .little) != std.hash.Crc32.hash(h[0..44])) return error.InvalidPackHeader;
    const len = std.mem.readInt(u32, h[8..12], .little);
    if (len == 0 or len > max_chunk) return error.InvalidChunkLength;
    if (bytes.len - offset - header_size < len) return error.TornPackRecord;
    const data = bytes[offset+header_size..][0..len];
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(data, &digest, .{});
    if (!std.mem.eql(u8, &digest, h[12..44])) return error.CorruptChunk;
    return .{ .digest = digest, .data = data, .next = offset + header_size + len };
}

test "pack record roundtrip and torn or corrupt payload" {
    const a = std.testing.allocator;
    const bytes = try encode(a, "chunk");
    defer a.free(bytes);
    const r = try decode(bytes, 0);
    try std.testing.expectEqualStrings("chunk", r.data);
    try std.testing.expectEqual(bytes.len, r.next);
    try std.testing.expectError(error.TornPackRecord, decode(bytes[0..bytes.len-1], 0));
    bytes[header_size] ^= 1;
    try std.testing.expectError(error.CorruptChunk, decode(bytes, 0));
}

test "sealed pack rejects missing or modified footer" {
    const a = std.testing.allocator;
    const record = try encode(a, "record");
    defer a.free(record);
    const body = try std.mem.concat(a, u8, &.{ seal_header, record });
    defer a.free(body);
    const footer = seal(body);
    const bytes = try std.mem.concat(a, u8, &.{ body, &footer });
    defer a.free(bytes);
    try std.testing.expectEqual(body.len, (try bounds(bytes)).end);
    try std.testing.expectError(error.InvalidPackSeal, bounds(bytes[0..bytes.len-1]));
    bytes[seal_header.len] ^= 1;
    try std.testing.expectError(error.InvalidPackSeal, bounds(bytes));
}

test "sealed empty pack preserves ordinal after compaction" {
    const a = std.testing.allocator;
    const footer = seal(seal_header);
    const bytes = try std.mem.concat(a, u8, &.{ seal_header, &footer });
    defer a.free(bytes);
    const b = try bounds(bytes);
    try std.testing.expectEqual(b.start, b.end);
    try std.testing.expectError(error.InvalidPackHeader, bounds(""));
}
