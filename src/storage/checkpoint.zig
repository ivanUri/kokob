const std = @import("std");
const format = @import("../core/format.zig");

pub const magic = "KOBP";
pub const version: u16 = 1;
pub const encoded_size: usize = 76;
pub const Checkpoint = struct {
    generation: u64,
    last_sequence: u64,
    committed_transactions: u64,
    committed_operations: u64,
    log_digest: [format.digest_size]u8,
};

pub fn encode(value: Checkpoint) [encoded_size]u8 {
    var out: [encoded_size]u8 = @splat(0);
    @memcpy(out[0..4], magic);
    std.mem.writeInt(u16, out[4..6], version, .little);
    std.mem.writeInt(u64, out[8..16], value.generation, .little);
    std.mem.writeInt(u64, out[16..24], value.last_sequence, .little);
    std.mem.writeInt(u64, out[24..32], value.committed_transactions, .little);
    std.mem.writeInt(u64, out[32..40], value.committed_operations, .little);
    @memcpy(out[40..72], &value.log_digest);
    std.mem.writeInt(u32, out[72..76], std.hash.Crc32.hash(out[0..72]), .little);
    return out;
}
pub fn decode(bytes: []const u8) !Checkpoint {
    if (bytes.len != encoded_size or !std.mem.eql(u8, bytes[0..4], magic)) return error.InvalidCheckpoint;
    if (std.mem.readInt(u16, bytes[4..6], .little) != version) return error.UnsupportedCheckpointVersion;
    if (std.hash.Crc32.hash(bytes[0..72]) != std.mem.readInt(u32, bytes[72..76], .little)) return error.CheckpointChecksumMismatch;
    var digest: [format.digest_size]u8 = undefined;
    @memcpy(&digest, bytes[40..72]);
    return .{
        .generation = std.mem.readInt(u64, bytes[8..16], .little),
        .last_sequence = std.mem.readInt(u64, bytes[16..24], .little),
        .committed_transactions = std.mem.readInt(u64, bytes[24..32], .little),
        .committed_operations = std.mem.readInt(u64, bytes[32..40], .little),
        .log_digest = digest,
    };
}
pub fn save(allocator: std.mem.Allocator, io: std.Io, root: []const u8, value: Checkpoint) !void {
    const path = try allocator.print("{s}/state/checkpoint-{d}.bin", .{ root, value.generation % 2 });
    defer allocator.free(path);
    const bytes = encode(value);
    const file = try std.Io.Dir.cwd().createFile(io, path, .{ .truncate = true, .lock = .exclusive });
    defer file.close(io);
    try file.writePositionalAll(io, &bytes, 0);
    try file.sync(io);
}
pub fn load(allocator: std.mem.Allocator, io: std.Io, root: []const u8) !?Checkpoint {
    var best: ?Checkpoint = null;
    inline for (.{ 0, 1 }) |slot| {
        const path = try allocator.print("{s}/state/checkpoint-{d}.bin", .{ root, slot });
        defer allocator.free(path);
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(encoded_size)) catch continue;
        defer allocator.free(bytes);
        const candidate = decode(bytes) catch continue;
        if (best == null or candidate.generation > best.?.generation) best = candidate;
    }
    return best;
}
test "checkpoint roundtrip and checksum" {
    const original = Checkpoint{ .generation = 4, .last_sequence = 8, .committed_transactions = 2, .committed_operations = 3, .log_digest = @splat(0x33) };
    const bytes = encode(original);
    const decoded = try decode(&bytes);
    try std.testing.expectEqual(original.generation, decoded.generation);
    try std.testing.expectEqual(original.last_sequence, decoded.last_sequence);
    var bad = bytes;
    bad[10] ^= 1;
    try std.testing.expectError(error.CheckpointChecksumMismatch, decode(&bad));
}
