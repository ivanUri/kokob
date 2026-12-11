const std = @import("std");
pub const header_size = 48;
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
