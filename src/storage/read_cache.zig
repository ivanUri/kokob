const std = @import("std");
const A = std.mem.Allocator;
pub const max_entries = 256;
pub const Stats = struct { hits: u64 = 0, misses: u64 = 0, evictions: u64 = 0, bytes: usize = 0, entries: usize = 0 };
const Entry = struct { digest: [32]u8, data: []u8, touched: u64 };
/// Private per-reader cache of previously authenticated immutable chunks.
/// No borrowed bytes escape; verification and writer paths never use it.
pub const Cache = struct {
    budget: usize = 0,
    entries: std.ArrayList(Entry) = .empty,
    clock: u64 = 0,
    stats: Stats = .{},
    pub fn clear(self: *Cache, a: A) void {
        for (self.entries.items) |entry| a.free(entry.data);
        self.entries.deinit(a);
        self.entries = .empty;
        self.stats.bytes = 0; self.stats.entries = 0; self.clock = 0;
    }
    pub fn setBudget(self: *Cache, a: A, bytes: usize) void {
        self.clear(a);
        self.budget = @min(bytes, 64*1024*1024);
    }
    fn tick(self: *Cache) u64 {
        if (self.clock == std.math.maxInt(u64)) {
            // Extremely rare reset, ordering may change but identity cannot.
            for (self.entries.items) |*entry| entry.touched = 0;
            self.clock = 0;
        }
        self.clock += 1; return self.clock;
    }
    pub fn get(self: *Cache, a: A, digest: [32]u8) !?[]u8 {
        if (self.budget == 0) return null;
        for (self.entries.items) |*entry| {
            if (!std.mem.eql(u8, &entry.digest, &digest)) continue;
            const out = try a.dupe(u8, entry.data);
            entry.touched = self.tick();
            self.stats.hits +|= 1;
            return out;
        }
        self.stats.misses +|= 1; return null;
    }
    fn evict(self: *Cache, a: A) void {
        var oldest: usize = 0;
        for (self.entries.items, 0..) |entry, i| if (entry.touched < self.entries.items[oldest].touched) { oldest = i; };
        const entry = self.entries.swapRemove(oldest);
        self.stats.bytes -= entry.data.len;
        a.free(entry.data);
        self.stats.entries = self.entries.items.len;
        self.stats.evictions +|= 1;
    }
    pub fn remember(self: *Cache, a: A, digest: [32]u8, data: []const u8) void {
        if (data.len == 0 or data.len > self.budget) return;
        for (self.entries.items) |entry| if (std.mem.eql(u8, &entry.digest, &digest)) return;
        while (self.stats.bytes > self.budget - data.len or self.entries.items.len >= max_entries) self.evict(a);
        self.entries.ensureUnusedCapacity(a, 1) catch return;
        const owned = a.dupe(u8, data) catch return; // optional optimization
        const touched = self.tick();
        self.entries.appendAssumeCapacity(.{ .digest = digest, .data = owned, .touched = touched });
        self.stats.bytes += owned.len;
        self.stats.entries = self.entries.items.len;
    }
};
test "cache respects byte cap and evicts least recently used" {
    const a = std.testing.allocator;
    var cache: Cache = .{}; defer cache.clear(a);
    cache.setBudget(a, 8);
    cache.remember(a, @splat(1), "aaaa");
    cache.remember(a, @splat(2), "bbbb");
    const hit = (try cache.get(a, @splat(1))).?; defer a.free(hit);
    hit[0] = 'z'; // caller cannot mutate cached bytes
    cache.remember(a, @splat(3), "cccc");
    try std.testing.expect((try cache.get(a, @splat(2))) == null);
    const retained = (try cache.get(a, @splat(1))).?; defer a.free(retained);
    try std.testing.expectEqualStrings("aaaa", retained);
    try std.testing.expectEqual(@as(usize, 8), cache.stats.bytes);
    try std.testing.expectEqual(@as(u64, 1), cache.stats.evictions);
    cache.setBudget(a, 0);
    try std.testing.expectEqual(@as(usize, 0), cache.stats.bytes);
}
