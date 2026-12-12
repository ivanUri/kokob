const std = @import("std");
const enabled = @import("build_options").zstd;
extern "c" fn ZSTD_versionNumber() c_uint;
pub fn version() ?u32 {
    if (comptime enabled) return ZSTD_versionNumber();
    return null;
}
extern "c" fn ZSTD_compressBound(usize) usize;
extern "c" fn ZSTD_compress([*]u8, usize, [*]const u8, usize, c_int) usize;
extern "c" fn ZSTD_decompress([*]u8, usize, [*]const u8, usize) usize;
extern "c" fn ZSTD_isError(usize) c_uint;
extern "c" fn ZSTD_getFrameContentSize([*]const u8, usize) c_ulonglong;
extern "c" fn ZSTD_findFrameCompressedSize([*]const u8, usize) usize;
pub const max_chunk = 4 * 1024 * 1024;
pub const Policy = struct { level: i32 = 3, threshold: usize = 1024, min_savings: usize = 64 };
pub fn compress(a: std.mem.Allocator, data: []const u8, policy: Policy) !?[]u8 {
    if (data.len == 0 or data.len > max_chunk) return error.InvalidChunkLength;
    if (policy.level < 1 or policy.level > 19) return error.InvalidCompressionLevel;
    if (comptime !enabled) return error.UnsupportedCodec;
    if (data.len < policy.threshold) return null;
    const bound = ZSTD_compressBound(data.len);
    if (bound == 0 or ZSTD_isError(bound) != 0) return error.CompressionFailed;
    const tmp = try a.alloc(u8, bound);
    defer a.free(tmp);
    const n = ZSTD_compress(tmp.ptr, tmp.len, data.ptr, data.len, policy.level);
    if (ZSTD_isError(n) != 0) return error.CompressionFailed;
    if (n >= data.len or data.len - n < @max(policy.min_savings, 4)) return null;
    return try a.dupe(u8, tmp[0..n]);
}
pub fn decompress(a: std.mem.Allocator, data: []const u8, expected: usize) ![]u8 {
    if (expected == 0 or expected > max_chunk or data.len == 0 or data.len >= expected) return error.InvalidChunkLength;
    if (comptime !enabled) return error.UnsupportedCodec;
    if (ZSTD_getFrameContentSize(data.ptr, data.len) != expected) return error.InvalidCompressedFrame;
    const frame = ZSTD_findFrameCompressedSize(data.ptr, data.len);
    if (ZSTD_isError(frame) != 0 or frame != data.len) return error.InvalidCompressedFrame;
    const out = try a.alloc(u8, expected);
    errdefer a.free(out);
    const n = ZSTD_decompress(out.ptr, out.len, data.ptr, data.len);
    if (ZSTD_isError(n) != 0 or n != expected) return error.InvalidCompressedFrame;
    return out;
}
test "zstd exact length and incompressible fallback" {
    if (comptime !enabled) return error.SkipZigTest;
    const a = std.testing.allocator;
    const input: [8192]u8 = @splat(42);
    const encoded = (try compress(a, &input, .{})).?;
    defer a.free(encoded);
    const decoded = try decompress(a, encoded, input.len);
    defer a.free(decoded);
    try std.testing.expectEqualSlices(u8, &input, decoded);
    try std.testing.expectError(error.InvalidCompressedFrame, decompress(a, encoded, input.len + 1));
    try std.testing.expectError(error.InvalidChunkLength, decompress(a, encoded, max_chunk + 1));
    try std.testing.expect((try compress(a, "small", .{})) == null);
}


test "zstd rejects truncated and concatenated frames" {
    if (comptime !enabled) return error.SkipZigTest;
    const a = std.testing.allocator;
    const input: [8192]u8 = @splat(42);
    const encoded = (try compress(a, &input, .{})).?;
    defer a.free(encoded);
    try std.testing.expectError(error.InvalidCompressedFrame, decompress(a, encoded[0..encoded.len - 1], input.len));
    const joined = try a.alloc(u8, encoded.len * 2);
    defer a.free(joined);
    @memcpy(joined[0..encoded.len], encoded);
    @memcpy(joined[encoded.len..], encoded);
    try std.testing.expectError(error.InvalidCompressedFrame, decompress(a, joined, input.len));
}
