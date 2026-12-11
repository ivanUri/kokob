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
        const prior = if (old) |v| v.len + name.len else 0;
        if (state.len > max_bytes or self.bytes - prior + state.len + name.len > max_bytes) return error.SnapshotRegistryTooLarge;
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
        self.bytes = self.bytes - prior + state.len + name.len;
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
    pub fn clone(self: *const Registry) !Registry {
        var result = init(self.allocator);
        errdefer result.deinit();
        var it = self.entries.iterator();
        while (it.next()) |e| try result.put(e.key_ptr.*, e.value_ptr.*);
        return result;
    }
};
