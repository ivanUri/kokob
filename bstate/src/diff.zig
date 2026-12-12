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

test "diff classifies all content changes" {
    const a = std.testing.allocator;
    const id = "00000000000000000000000000000000";
    const zero = "0000000000000000000000000000000000000000000000000000000000000000";
    const one = "1000000000000000000000000000000000000000000000000000000000000000";
    const before = [_]manifest.Entry{
        .{ .key = "a", .revision = id, .sha256 = zero },
        .{ .key = "b", .revision = id, .sha256 = zero },
    };
    const after = [_]manifest.Entry{
        .{ .key = "b", .revision = id, .sha256 = one },
        .{ .key = "c", .revision = id, .sha256 = zero },
    };
    const rows = try compare(a, .{ .entries = &before }, .{ .entries = &after });
    defer a.free(rows);
    try std.testing.expectEqual(@as(usize, 3), rows.len);
    try std.testing.expectEqual(Kind.removed, rows[0].kind);
    try std.testing.expectEqual(Kind.modified, rows[1].kind);
    try std.testing.expectEqual(Kind.added, rows[2].kind);
}
