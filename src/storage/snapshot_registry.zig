const std = @import("std");
const Catalog = @import("catalog.zig").Catalog;
const key = @import("../core/key.zig");

pub const Registry = struct {
    allocator: std.mem.Allocator,
    entries: std.StringHashMap([]u8),
    bytes: usize = 0,
    const max_bytes = 60 * 1024 * 1024;

    pub fn init(a: std.mem.Allocator) Registry {
        return .{ .allocator = a, .entries = std.StringHashMap([]u8).init(a) };
    }
    pub fn deinit(self: *Registry) void {
        var it = self.entries.iterator();
        while (it.next()) |e| {
            self.allocator.free(e.key_ptr.*);
            self.allocator.free(e.value_ptr.*);
        }
        self.entries.deinit();
    }
    fn put(self: *Registry, name: []const u8, state: []const u8) !void {
        if (!key.isSafeName(name) or name.len > 180) return error.InvalidSnapshotName;
        const old = self.entries.get(name);
        const prior = if (old) |v| v.len + name.len + 6 else 0;
        if (state.len > max_bytes or self.bytes - prior + state.len + name.len + 6 > max_bytes) return error.SnapshotRegistryTooLarge;
        const copy = try self.allocator.dupe(u8, state);
        errdefer self.allocator.free(copy);
        if (self.entries.getPtr(name)) |v| {
            self.allocator.free(v.*);
            v.* = copy;
        } else {
            const owned = try self.allocator.dupe(u8, name);
            errdefer self.allocator.free(owned);
            try self.entries.put(owned, copy);
        }
        self.bytes = self.bytes - prior + state.len + name.len + 6;
    }
    pub fn apply(self: *Registry, payload: []const u8) !void {
        if (payload.len < 3 or payload[0] != 2) return error.InvalidOperation;
        const n = std.mem.readInt(u16, payload[1..3], .little);
        if (n == 0 or payload.len < 3 + @as(usize, n)) return error.InvalidOperation;
        const state = payload[3 + @as(usize, n)..];
        var parsed = try Catalog.decode(self.allocator, state);
        defer parsed.deinit();
        try self.put(payload[3..3 + @as(usize, n)], state);
    }
    fn less(_: void, a: []const u8, b: []const u8) bool {
        return std.mem.order(u8, a, b) == .lt;
    }
    pub fn encode(self: *const Registry) ![]u8 {
        const keys = try self.allocator.alloc([]const u8, self.entries.count());
        defer self.allocator.free(keys);
        var it = self.entries.keyIterator();
        var i: usize = 0;
        while (it.next()) |k| : (i += 1) keys[i] = k.*;
        std.mem.sort([]const u8, keys, {}, less);
        const size = self.bytes;
        if (size > max_bytes) return error.SnapshotRegistryTooLarge;
        const out = try self.allocator.alloc(u8, size);
        var pos: usize = 0;
        for (keys) |k| {
            const state = self.entries.get(k).?;
            std.mem.writeInt(u16, out[pos..][0..2], @intCast(k.len), .little);
            std.mem.writeInt(u32, out[pos+2..][0..4], @intCast(state.len), .little);
            pos += 6;
            @memcpy(out[pos..][0..k.len], k);
            pos += k.len;
            @memcpy(out[pos..][0..state.len], state);
            pos += state.len;
        }
        return out;
    }
    pub fn decode(a: std.mem.Allocator, bytes: []const u8) !Registry {
        if (bytes.len > max_bytes) return error.SnapshotRegistryTooLarge;
        var result = init(a);
        errdefer result.deinit();
        var pos: usize = 0;
        while (pos < bytes.len) {
            if (bytes.len - pos < 6) return error.InvalidSnapshotImage;
            const n: usize = std.mem.readInt(u16, bytes[pos..][0..2], .little);
            const len: usize = std.mem.readInt(u32, bytes[pos+2..][0..4], .little);
            pos += 6;
            if (n > bytes.len - pos or len > bytes.len - pos - n) return error.InvalidSnapshotImage;
            const name = bytes[pos..][0..n];
            const state = bytes[pos+n..][0..len];
            if (result.entries.contains(name)) return error.InvalidSnapshotImage;
            var parsed = try Catalog.decode(a, state);
            defer parsed.deinit();
            try result.put(name, state);
            pos += n + len;
        }
        return result;
    }
    pub fn clone(self: *const Registry) !Registry {
        var result = init(self.allocator);
        errdefer result.deinit();
        var it = self.entries.iterator();
        while (it.next()) |e| try result.put(e.key_ptr.*, e.value_ptr.*);
        return result;
    }
};

test "registry replacement and clone preserve encoded budget" {
    const a = std.testing.allocator;
    var registry = Registry.init(a);
    defer registry.deinit();
    try registry.put("z", "");
    try registry.put("a", "");
    try registry.put("z", "");
    const encoded = try registry.encode();
    defer a.free(encoded);
    try std.testing.expectEqual(@as(usize, 14), encoded.len);
    var decoded = try Registry.decode(a, encoded);
    defer decoded.deinit();
    var copy = try decoded.clone();
    defer copy.deinit();
    const again = try copy.encode();
    defer a.free(again);
    try std.testing.expectEqualSlices(u8, encoded, again);
    try std.testing.expectError(error.InvalidSnapshotImage, Registry.decode(a, encoded[0..encoded.len-1]));
}
