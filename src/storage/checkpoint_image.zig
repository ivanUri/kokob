const std = @import("std");
const format = @import("../core/format.zig");

pub const magic = "KOCI";
pub const version: u16 = 2;
pub const header_size: usize = 80;
pub const max_image_bytes: usize = 60 * 1024 * 1024;

pub const Image = struct {
    generation: u64,
    last_sequence: u64,
    committed_transactions: u64,
    committed_operations: u64,
    log_digest: [format.digest_size]u8,
    state: []const u8,
    registry: ?[]const u8 = null,
};

pub fn encode(allocator: std.mem.Allocator, image: Image) ![]u8 {
    const registry = image.registry orelse "";
    if (image.state.len > max_image_bytes - header_size - 4 or registry.len > max_image_bytes - header_size - 4 - image.state.len) return error.ImageTooLarge;
    const out = try allocator.alloc(u8, header_size + image.state.len + registry.len + 4);
    @memset(out, 0);
    @memcpy(out[0..4], magic);
    std.mem.writeInt(u16, out[4..6], version, .little);
    std.mem.writeInt(u64, out[8..16], image.generation, .little);
    std.mem.writeInt(u64, out[16..24], image.last_sequence, .little);
    std.mem.writeInt(u64, out[24..32], image.committed_transactions, .little);
    std.mem.writeInt(u64, out[32..40], image.committed_operations, .little);
    @memcpy(out[40..72], &image.log_digest);
    std.mem.writeInt(u64, out[72..80], image.state.len, .little);
    @memcpy(out[header_size .. header_size + image.state.len], image.state);
    @memcpy(out[header_size + image.state.len .. out.len - 4], registry);
    std.mem.writeInt(u32, out[out.len - 4 ..][0..4], std.hash.Crc32.hash(out[0 .. out.len - 4]), .little);
    return out;
}

pub fn decode(bytes: []const u8) !Image {
    if (bytes.len < header_size + 4 or bytes.len > max_image_bytes) return error.InvalidCheckpointImage;
    if (!std.mem.eql(u8, bytes[0..4], magic)) return error.InvalidCheckpointImage;
    const v = std.mem.readInt(u16, bytes[4..6], .little);
    if (v != 1 and v != version) return error.UnsupportedCheckpointImageVersion;
    const state_len = std.mem.readInt(u64, bytes[72..80], .little);
    if (state_len > bytes.len - header_size - 4 or (v == 1 and state_len != bytes.len - header_size - 4)) return error.InvalidCheckpointImage;
    if (std.hash.Crc32.hash(bytes[0 .. bytes.len - 4]) != std.mem.readInt(u32, bytes[bytes.len - 4 ..][0..4], .little)) return error.CheckpointImageChecksumMismatch;
    var digest: [format.digest_size]u8 = undefined;
    @memcpy(&digest, bytes[40..72]);
    return .{
        .generation = std.mem.readInt(u64, bytes[8..16], .little),
        .last_sequence = std.mem.readInt(u64, bytes[16..24], .little),
        .committed_transactions = std.mem.readInt(u64, bytes[24..32], .little),
        .committed_operations = std.mem.readInt(u64, bytes[32..40], .little),
        .log_digest = digest,
        .state = bytes[header_size .. header_size + @as(usize, @intCast(state_len))],
        .registry = if (v == 2) bytes[header_size + @as(usize, @intCast(state_len)) .. bytes.len - 4] else null,
    };
}

test "checkpoint image roundtrip and detects corruption" {
    const a = std.testing.allocator;
    const encoded = try encode(a, .{
        .generation = 7,
        .last_sequence = 19,
        .committed_transactions = 3,
        .committed_operations = 8,
        .log_digest = @splat(0x5a),
        .state = "catalog-state",
        .registry = "registry-state",
    });
    defer a.free(encoded);
    const decoded = try decode(encoded);
    try std.testing.expectEqual(@as(u64, 7), decoded.generation);
    try std.testing.expectEqual(@as(u64, 19), decoded.last_sequence);
    try std.testing.expectEqualStrings("catalog-state", decoded.state);
    try std.testing.expectEqualStrings("registry-state", decoded.registry.?);
    const corrupted = try a.dupe(u8, encoded);
    defer a.free(corrupted);
    corrupted[header_size] ^= 1;
    try std.testing.expectError(error.CheckpointImageChecksumMismatch, decode(corrupted));
}


test "legacy v1 catalog checkpoint remains decodable without version sidecar" {
    const a = std.testing.allocator;
    const bytes = try encode(a, .{
        .generation = 1, .last_sequence = 3, .committed_transactions = 1,
        .committed_operations = 1, .log_digest = @splat(1), .state = "catalog",
    });
    defer a.free(bytes);
    std.mem.writeInt(u16, bytes[4..6], 1, .little);
    std.mem.writeInt(u32, bytes[bytes.len-4..][0..4], std.hash.Crc32.hash(bytes[0..bytes.len-4]), .little);
    const image = try decode(bytes);
    try std.testing.expectEqualStrings("catalog", image.state);
    try std.testing.expect(image.registry == null);
}
