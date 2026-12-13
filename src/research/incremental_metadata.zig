const std = @import("std");

/// SE14 prototype: immutable roots with bounded copy-insert update batches.
/// The prototype has no on-disk authority and uses arena-like ownership: the
/// Engine owns every root until deinit.
pub const Entry = struct { key: u64, value: u64, tombstone: bool = false };
pub const max_updates = 1024;

pub const Root = struct {
    version: u64,
    parent: ?*const Root,
    changes: []const Entry,
};

pub const Engine = struct {
    allocator: std.mem.Allocator,
    roots: std.ArrayList(*Root) = .empty,
    next_version: u64 = 1,

    pub fn init(allocator: std.mem.Allocator) Engine {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Engine) void {
        for (self.roots.items) |root| {
            self.allocator.free(root.changes);
            self.allocator.destroy(root);
        }
        self.roots.deinit(self.allocator);
    }

    pub fn empty(self: *Engine) !*const Root {
        const root = try self.allocator.create(Root);
        errdefer self.allocator.destroy(root);
        const changes = try self.allocator.dupe(Entry, &[_]Entry{});
        errdefer self.allocator.free(changes);
        root.* = .{ .version = self.next_version, .parent = null, .changes = changes };
        try self.roots.append(self.allocator, root);
        self.next_version += 1;
        return root;
    }

    pub fn apply(self: *Engine, parent: *const Root, updates: []const Entry) !*const Root {
        if (updates.len > max_updates) return error.UpdateLimit;
        var keys = std.AutoHashMap(u64, void).init(self.allocator);
        defer keys.deinit();
        for (updates) |update| {
            if (keys.contains(update.key)) return error.DuplicateKey;
            try keys.put(update.key, {});
        }
        const root = try self.allocator.create(Root);
        errdefer self.allocator.destroy(root);
        const owned = try self.allocator.dupe(Entry, updates);
        errdefer self.allocator.free(owned);
        root.* = .{ .version = self.next_version, .parent = parent, .changes = owned };
        try self.roots.append(self.allocator, root);
        self.next_version += 1;
        return root;
    }

    pub fn get(root: *const Root, key: u64) ?Entry {
        var current: ?*const Root = root;
        while (current) |item| {
            for (item.changes) |change| if (change.key == key) return if (change.tombstone) null else change;
            current = item.parent;
        }
        return null;
    }
};

test "incremental roots preserve old snapshots and apply bounded batches" {
    var engine = Engine.init(std.testing.allocator);
    defer engine.deinit();
    const empty = try engine.empty();
    const first = try engine.apply(empty, &.{.{ .key = 7, .value = 10 }});
    const second = try engine.apply(first, &.{ .{ .key = 7, .value = 11 }, .{ .key = 8, .value = 12 } });
    try std.testing.expectEqual(@as(?u64, 10), Engine.get(first, 7).?.value);
    try std.testing.expectEqual(@as(?u64, 11), Engine.get(second, 7).?.value);
    try std.testing.expectEqual(@as(?u64, 12), Engine.get(second, 8).?.value);
}

test "incremental batches reject duplicate keys before publication" {
    var engine = Engine.init(std.testing.allocator);
    defer engine.deinit();
    const empty = try engine.empty();
    try std.testing.expectError(error.DuplicateKey, engine.apply(empty, &.{ .{ .key = 1, .value = 1 }, .{ .key = 1, .value = 2 } }));
    try std.testing.expect(Engine.get(empty, 1) == null);
}

test "incremental roots match a bounded reference map" {
    var engine = Engine.init(std.testing.allocator);
    defer engine.deinit();
    var root = try engine.empty();
    var expected: [17]?u64 = undefined;
    @memset(&expected, null);

    for (0..128) |i| {
        const key: u64 = @intCast(i % expected.len);
        const value: u64 = @intCast(1000 + i);
        const update = [_]Entry{.{ .key = key, .value = value }};
        root = try engine.apply(root, &update);
        expected[key] = value;
        for (expected, 0..) |want, check_key| {
            const got = Engine.get(root, @intCast(check_key));
            if (want) |value_expected| {
                try std.testing.expectEqual(value_expected, got.?.value);
            } else {
                try std.testing.expect(got == null);
            }
        }
    }
}

test "incremental tombstones hide values without changing older roots" {
    var engine = Engine.init(std.testing.allocator);
    defer engine.deinit();
    const empty = try engine.empty();
    const live = try engine.apply(empty, &.{.{ .key = 9, .value = 42 }});
    const deleted = try engine.apply(live, &.{.{ .key = 9, .value = 0, .tombstone = true }});
    try std.testing.expectEqual(@as(u64, 42), Engine.get(live, 9).?.value);
    try std.testing.expect(Engine.get(deleted, 9) == null);
}

fn allocationFailureScenario(allocator: std.mem.Allocator) !void {
    var engine = Engine.init(allocator);
    defer engine.deinit();
    const empty = try engine.empty();
    const updates = [_]Entry{
        .{ .key = 11, .value = 1 },
        .{ .key = 12, .value = 2 },
    };
    const root = try engine.apply(empty, &updates);
    try std.testing.expectEqual(@as(?u64, 1), Engine.get(root, 11).?.value);
}

test "incremental roots roll back every injected allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, allocationFailureScenario, .{});
}
