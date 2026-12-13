const std = @import("std");
const persistent = @import("metadata_reclamation");

/// SE14 prototype: an incremental metadata engine backed by the persistent
/// reclamation tree. This remains research-only: it has no WAL, checkpoint,
/// pack, or Core integration authority.
pub const Entry = struct { key: u64, value: u64, tombstone: bool = false };
pub const max_updates = persistent.max_updates;

pub const Root = struct {
    inner: *persistent.Root,
    version: u64,
    active: bool = true,
};

pub const Engine = struct {
    allocator: std.mem.Allocator,
    storage: persistent.Engine,
    roots: std.ArrayList(*Root) = .empty,

    pub fn init(allocator: std.mem.Allocator) Engine {
        return .{ .allocator = allocator, .storage = persistent.Engine.init(allocator) };
    }

    pub fn deinit(self: *Engine) void {
        for (self.roots.items) |root| {
            if (root.active) self.release(root);
            self.allocator.destroy(root);
        }
        self.roots.deinit(self.allocator);
        self.storage.deinit();
    }

    pub fn empty(self: *Engine) !*Root {
        const inner = try self.storage.empty();
        errdefer self.storage.release(inner);
        return self.wrap(inner);
    }

    pub fn apply(self: *Engine, parent: *const Root, updates: []const Entry) !*Root {
        if (!parent.active) return error.InactiveRoot;
        if (updates.len > max_updates) return error.UpdateLimit;

        const converted = try self.allocator.alloc(persistent.Entry, updates.len);
        defer self.allocator.free(converted);
        for (updates, 0..) |update, index| {
            converted[index] = .{
                .key = keyFor(update.key),
                .value = update.value,
                .tombstone = update.tombstone,
            };
        }

        const inner = try self.storage.apply(parent.inner, converted);
        errdefer self.storage.release(inner);
        return self.wrap(inner);
    }

    pub fn release(self: *Engine, root: *Root) void {
        if (!root.active) return;
        root.active = false;
        self.storage.release(root.inner);
    }

    pub fn get(root: *const Root, key: u64) ?Entry {
        if (!root.active) return null;
        return if (persistent.Engine.get(root.inner, keyFor(key))) |value|
            .{ .key = key, .value = value }
        else
            null;
    }

    pub fn nodeCount(self: *const Engine) usize {
        return self.storage.nodeCount();
    }

    pub fn peakNodeCount(self: *const Engine) usize {
        return self.storage.peakNodeCount();
    }

    fn wrap(self: *Engine, inner: *persistent.Root) !*Root {
        const root = try self.allocator.create(Root);
        errdefer self.allocator.destroy(root);
        root.* = .{ .inner = inner, .version = inner.version };
        try self.roots.append(self.allocator, root);
        return root;
    }
};

fn keyFor(value: u64) persistent.Key {
    var result: persistent.Key = @splat(0);
    std.mem.writeInt(u64, result[8..16], value, .big);
    return result;
}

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

test "incremental roots reclaim released snapshots" {
    var engine = Engine.init(std.testing.allocator);
    defer engine.deinit();
    var root = try engine.empty();
    for (0..128) |i| {
        const update = [_]Entry{.{ .key = i % 17, .value = 1000 + i }};
        const next = try engine.apply(root, &update);
        engine.release(root);
        root = next;
    }
    try std.testing.expect(engine.nodeCount() > 0);
    engine.release(root);
    try std.testing.expectEqual(@as(usize, 0), engine.nodeCount());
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
    const updates = [_]Entry{ .{ .key = 11, .value = 1 }, .{ .key = 12, .value = 2 } };
    const root = try engine.apply(empty, &updates);
    engine.release(empty);
    engine.release(root);
    try std.testing.expectEqual(@as(usize, 0), engine.nodeCount());
}

test "incremental roots roll back every injected allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, allocationFailureScenario, .{});
}
