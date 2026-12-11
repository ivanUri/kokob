const std = @import("std");
const chunker = @import("chunker.zig");
pub const Entry = struct { digest: [32]u8, length: u32 };
pub const header_size = 56;
pub const entry_size = 36;
pub const max_entries = 65536;
pub const max_blob_bytes: u64 = 1024 * 1024 * 1024;

pub const Manifest = struct {
    digest: [32]u8,
    size: u64,
    algorithm: chunker.Algorithm,
    entries: []const Entry,

    pub fn validate(self: Manifest) !void {
        if (self.entries.len > max_entries or self.size > max_blob_bytes) return error.ManifestLimit;
        var total: u64 = 0;
        for (self.entries) |entry| {
            if (entry.length == 0 or entry.length > 4 * 1024 * 1024) return error.InvalidManifest;
            total += entry.length;
        }
        if (total != self.size) return error.InvalidManifest;
    }

    pub fn encode(self: Manifest, a: std.mem.Allocator) ![]u8 {
        try self.validate();
        const out = try a.alloc(u8, header_size + self.entries.len * entry_size + 4);
        @memset(out, 0);
        @memcpy(out[0..4], "KOBM");
        out[4] = 1;
        out[5] = @intFromEnum(self.algorithm);
        std.mem.writeInt(u64, out[8..16], self.size, .little);
        std.mem.writeInt(u32, out[16..20], @intCast(self.entries.len), .little);
        @memcpy(out[24..56], &self.digest);
        for (self.entries, 0..) |entry, i| {
            const p = header_size + i * entry_size;
            @memcpy(out[p..][0..32], &entry.digest);
            std.mem.writeInt(u32, out[p+32..][0..4], entry.length, .little);
        }
        std.mem.writeInt(u32, out[out.len-4..][0..4], std.hash.Crc32.hash(out[0..out.len-4]), .little);
        return out;
    }

    pub fn decode(a: std.mem.Allocator, bytes: []const u8) !Manifest {
        if (bytes.len < header_size + 4 or !std.mem.eql(u8, bytes[0..4], "KOBM") or bytes[4] != 1) return error.InvalidManifest;
        const algorithm: chunker.Algorithm = switch (bytes[5]) { 1 => .fixed_v1, 2 => .gear_v1, else => return error.InvalidManifest };
        if (bytes[6] != 0 or bytes[7] != 0 or std.mem.readInt(u32, bytes[20..24], .little) != 0) return error.InvalidManifest;
        const count = std.mem.readInt(u32, bytes[16..20], .little);
        if (count > max_entries or bytes.len != header_size + @as(usize, count) * entry_size + 4) return error.InvalidManifest;
        if (std.mem.readInt(u32, bytes[bytes.len-4..][0..4], .little) != std.hash.Crc32.hash(bytes[0..bytes.len-4])) return error.InvalidManifest;
        const entries = try a.alloc(Entry, count);
        errdefer a.free(entries);
        for (entries, 0..) |*entry, i| {
            const p = header_size + i * entry_size;
            entry.* = .{ .digest = bytes[p..][0..32].*, .length = std.mem.readInt(u32, bytes[p+32..][0..4], .little) };
        }
        const result: Manifest = .{ .digest = bytes[24..56].*, .size = std.mem.readInt(u64, bytes[8..16], .little), .algorithm = algorithm, .entries = entries };
        try result.validate();
        return result;
    }
};

test "manifest roundtrip and corruption rejection" {
    const a = std.testing.allocator;
    const m: Manifest = .{ .digest = @splat(7), .size = 3, .algorithm = .gear_v1, .entries = &.{.{ .digest = @splat(9), .length = 3 }} };
    const bytes = try m.encode(a);
    defer a.free(bytes);
    const decoded = try Manifest.decode(a, bytes);
    defer a.free(decoded.entries);
    try std.testing.expectEqual(m.size, decoded.size);
    try std.testing.expectEqual(m.entries[0], decoded.entries[0]);
    bytes[24] ^= 1;
    try std.testing.expectError(error.InvalidManifest, Manifest.decode(a, bytes));
}
