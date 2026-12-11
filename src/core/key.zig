const std = @import("std");

/// Restrict logical keys and snapshot names to a portable single path component.
pub fn isSafeName(value: []const u8) bool {
    if (value.len == 0 or value.len > 180) return false;
    for (value) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-' and c != '.') return false;
    }
    return value[0] != '.' or (value.len > 1 and value[1] != '.');
}

test "safe names reject traversal and separators" {
    try std.testing.expect(isSafeName("homepage-v1"));
    try std.testing.expect(!isSafeName("../secret"));
    try std.testing.expect(!isSafeName("a/b"));
    try std.testing.expect(!isSafeName(""));
}
