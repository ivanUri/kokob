const std = @import("std");

/// Stable content identifier used by the v0 object format.
pub fn sha256Hex(data: []const u8) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(data, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

test "sha256 produces a 64-character lowercase hex digest" {
    const digest = sha256Hex("kokob");
    try std.testing.expectEqual(@as(usize, 64), digest.len);
    for (digest) |c| try std.testing.expect(std.ascii.isLower(c) or std.ascii.isDigit(c));
}
