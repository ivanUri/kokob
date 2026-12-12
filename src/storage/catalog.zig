const std = @import("std");
const key = @import("../core/key.zig");

pub const Catalog = struct {
    allocator: std.mem.Allocator,
    entries: std.StringHashMap([64]u8),
    serialized_size: usize = 0,
    pub const max_bytes = 60 * 1024 * 1024;

    pub fn init(a: std.mem.Allocator) Catalog {
        return .{ .allocator = a, .entries = std.StringHashMap([64]u8).init(a) };
    }
    pub fn deinit(self: *Catalog) void {
        var it = self.entries.keyIterator();
        while (it.next()) |k| self.allocator.free(k.*);
        self.entries.deinit();
    }
    pub fn put(self: *Catalog, name: []const u8, digest: []const u8) !void {
        if (!key.isSafeName(name) or name.len > 180) return error.InvalidKey;
        if (digest.len != 64) return error.InvalidDigest;
        for (digest) |c| if (!(c >= '0' and c <= '9') and !(c >= 'a' and c <= 'f')) return error.InvalidDigest;
        if (self.entries.getPtr(name)) |v| {
            v.* = digest[0..64].*;
            return;
        }
        if (self.serialized_size + name.len + 66 > max_bytes) return error.StateTooLarge;
        const owned = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(owned);
        try self.entries.put(owned, digest[0..64].*);
        self.serialized_size += name.len + 66;
    }
    pub fn decode(a: std.mem.Allocator, bytes: []const u8) !Catalog {
        if (bytes.len > max_bytes) return error.StateTooLarge;
        var result = init(a);
        errdefer result.deinit();
        var lines = std.mem.splitScalar(u8, bytes, '\n');
        while (lines.next()) |line| {
            if (line.len == 0) continue;
            const tab = std.mem.indexOfScalar(u8, line, '\t') orelse return error.InvalidManifest;
            if (result.entries.contains(line[0..tab])) return error.DuplicateCatalogKey;
            try result.put(line[0..tab], line[tab+1..]);
        }
        return result;
    }
    pub fn clone(self: *const Catalog) !Catalog {
        var result = init(self.allocator);
        errdefer result.deinit();
        try result.entries.ensureTotalCapacity(self.entries.count());
        var it = self.entries.iterator();
        while (it.next()) |entry| try result.put(entry.key_ptr.*, entry.value_ptr);
        return result;
    }
    pub fn find(self: *const Catalog, name: []const u8) ?[64]u8 {
        return self.entries.get(name);
    }
    fn less(_: void, a: []const u8, b: []const u8) bool {
        return std.mem.order(u8, a, b) == .lt;
    }
    pub fn encode(self: *const Catalog) ![]u8 {
        const keys = try self.allocator.alloc([]const u8, self.entries.count());
        defer self.allocator.free(keys);
        var it = self.entries.keyIterator();
        var i: usize = 0;
        while (it.next()) |k| : (i += 1) keys[i] = k.*;
        std.mem.sort([]const u8, keys, {}, less);
        const out = try self.allocator.alloc(u8, self.serialized_size);
        var pos: usize = 0;
        for (keys) |k| {
            @memcpy(out[pos..][0..k.len], k);
            pos += k.len;
            out[pos] = '\t';
            pos += 1;
            const digest = self.entries.get(k).?;
            @memcpy(out[pos..][0..64], &digest);
            pos += 64;
            out[pos] = '\n';
            pos += 1;
        }
        return out;
    }
};

test "catalog deterministic serialization and owned upsert" {
    const a = std.testing.allocator;
    var c = Catalog.init(a);
    defer c.deinit();
    const digest: [64]u8 = @splat('a');
    try c.put("z", &digest);
    try c.put("a", &digest);
    const bytes = try c.encode();
    defer a.free(bytes);
    try std.testing.expectEqual(@as(u8, 'a'), bytes[0]);
    var restored = try Catalog.decode(a, bytes);
    defer restored.deinit();
    try std.testing.expectEqual(digest, restored.find("z").?);
    const next: [64]u8 = @splat('b');
    try restored.put("z", &next);
    try std.testing.expectEqual(next, restored.find("z").?);
    try std.testing.expectEqual(@as(usize, 2), restored.entries.count());
}
