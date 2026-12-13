const std = @import("std");

/// SE13 prototype: a read-only reclamation plan for immutable metadata
/// generations. It never deletes or mutates a caller-owned generation set.
pub const Generation = struct {
    id: u64,
    parent: ?u64 = null,
    bytes: u64,
};

pub const Plan = struct {
    live_generations: u64 = 0,
    reclaimable_generations: u64 = 0,
    reclaimable_bytes: u64 = 0,

    pub fn isEmpty(self: Plan) bool {
        return self.reclaimable_generations == 0;
    }
};

pub fn plan(a: std.mem.Allocator, generations: []const Generation, roots: []const u64) !Plan {
    if (generations.len > 1_048_576 or roots.len > 1_048_576) return error.Limit;
    var index = std.AutoHashMap(u64, Generation).init(a);
    defer index.deinit();
    for (generations) |generation| {
        const entry = try index.getOrPut(generation.id);
        if (entry.found_existing) return error.DuplicateGeneration;
        entry.value_ptr.* = generation;
    }

    var live = std.AutoHashMap(u64, void).init(a);
    defer live.deinit();
    for (roots) |root| {
        var path = std.AutoHashMap(u64, void).init(a);
        defer path.deinit();
        var current = root;
        var hops: usize = 0;
        while (true) {
            if (hops >= generations.len + 1) return error.GenerationCycle;
            const generation = index.get(current) orelse return error.MissingGeneration;
            if (path.contains(current)) return error.GenerationCycle;
            try path.put(current, {});
            if (live.contains(current)) break;
            try live.put(current, {});
            hops += 1;
            current = generation.parent orelse break;
        }
    }

    var result: Plan = .{ .live_generations = live.count() };
    var iterator = index.iterator();
    while (iterator.next()) |entry| {
        if (!live.contains(entry.key_ptr.*)) {
            result.reclaimable_generations += 1;
            result.reclaimable_bytes += entry.value_ptr.bytes;
        }
    }
    return result;
}

test "reclamation keeps all ancestors of explicit roots" {
    const generations = [_]Generation{
        .{ .id = 1, .bytes = 100 },
        .{ .id = 2, .parent = 1, .bytes = 80 },
        .{ .id = 3, .parent = 2, .bytes = 60 },
        .{ .id = 4, .bytes = 40 },
    };
    const result = try plan(std.testing.allocator, &generations, &.{3});
    try std.testing.expectEqual(@as(u64, 3), result.live_generations);
    try std.testing.expectEqual(@as(u64, 1), result.reclaimable_generations);
    try std.testing.expectEqual(@as(u64, 40), result.reclaimable_bytes);
}

test "reclamation rejects cycles and missing roots" {
    const cycle = [_]Generation{
        .{ .id = 1, .parent = 2, .bytes = 1 },
        .{ .id = 2, .parent = 1, .bytes = 1 },
    };
    try std.testing.expectError(error.GenerationCycle, plan(std.testing.allocator, &cycle, &.{1}));
    const one = [_]Generation{.{ .id = 1, .bytes = 1 }};
    try std.testing.expectError(error.MissingGeneration, plan(std.testing.allocator, &one, &.{9}));
}

test "reclamation agrees with a bounded reference walk" {
    var generations: [256]Generation = undefined;
    for (&generations, 0..) |*generation, i| {
        generation.* = .{
            .id = @intCast(i),
            .parent = if (i == 0 or i % 16 == 0) null else @intCast(i - 1),
            .bytes = @intCast(i + 1),
        };
    }

    var expected_live: [256]bool = undefined;
    @memset(&expected_live, false);
    for ([_]u64{ 200, 255 }) |root| {
        var current = root;
        while (true) {
            expected_live[current] = true;
            const parent = generations[current].parent orelse break;
            current = parent;
        }
    }
    var expected_live_count: u64 = 0;
    var expected_reclaim_count: u64 = 0;
    var expected_reclaim_bytes: u64 = 0;
    for (expected_live, 0..) |is_live, i| {
        if (is_live) {
            expected_live_count += 1;
        } else {
            expected_reclaim_count += 1;
            expected_reclaim_bytes += i + 1;
        }
    }

    const result = try plan(std.testing.allocator, &generations, &.{ 200, 255 });
    try std.testing.expectEqual(expected_live_count, result.live_generations);
    try std.testing.expectEqual(expected_reclaim_count, result.reclaimable_generations);
    try std.testing.expectEqual(expected_reclaim_bytes, result.reclaimable_bytes);
}
