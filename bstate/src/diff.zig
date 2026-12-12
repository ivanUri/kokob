const std = @import("std");
const manifest = @import("manifest.zig");
pub const Kind = enum { added, removed, modified };
pub const Change = struct { key: []const u8, kind: Kind };

/// Returned keys borrow input manifests; caller owns returned slice.
pub fn compare(a: std.mem.Allocator, before: manifest.Manifest, after: manifest.Manifest) ![]Change {
    try before.validate();
    try after.validate();
    var rows: std.ArrayList(Change) = .empty;
    errdefer rows.deinit(a);
    var i: usize = 0;
    var j: usize = 0;
    while (i < before.entries.len or j < after.entries.len) {
        const order: std.math.Order = if (i == before.entries.len) .gt else if (j == after.entries.len) .lt else std.mem.order(u8, before.entries[i].key, after.entries[j].key);
        switch (order) {
            .lt => { try rows.append(a, .{ .key = before.entries[i].key, .kind = .removed }); i += 1; },
            .gt => { try rows.append(a, .{ .key = after.entries[j].key, .kind = .added }); j += 1; },
            .eq => {
                if (!std.ascii.eqlIgnoreCase(before.entries[i].sha256, after.entries[j].sha256))
                    try rows.append(a, .{ .key = after.entries[j].key, .kind = .modified });
                i += 1; j += 1;
            },
        }
    }
    return rows.toOwnedSlice(a);
}
test "empty states compare without changes" {
    const a = std.testing.allocator;
    const rows = try compare(a, .{ .entries = &.{} }, .{ .entries = &.{} });
    defer a.free(rows);
    try std.testing.expectEqual(@as(usize, 0), rows.len);
}
