const std = @import("std");

/// SE13 research prototype: a persistent binary metadata tree with explicit
/// root ownership and reference-counted node reclamation. It has no WAL,
/// checkpoint, pack, or Core integration authority.
pub const Key = [16]u8;
pub const Entry = struct { key: Key, value: u64, tombstone: bool = false };
pub const max_updates = 1024;

const Node = struct {
    children: [2]?*Node = .{ null, null },
    value: ?u64 = null,
    refs: usize = 1,
};

pub const node_size = @sizeOf(Node);

pub const Root = struct {
    node: ?*Node,
    version: u64,
    active: bool = true,
};

pub const Engine = struct {
    allocator: std.mem.Allocator,
    roots: std.ArrayList(*Root) = .empty,
    next_version: u64 = 1,
    current_nodes: usize = 0,
    peak_nodes: usize = 0,

    pub fn init(allocator: std.mem.Allocator) Engine {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Engine) void {
        for (self.roots.items) |root| {
            if (root.active) self.release(root);
            self.allocator.destroy(root);
        }
        self.roots.deinit(self.allocator);
    }

    pub fn empty(self: *Engine) !*Root {
        const root = try self.allocator.create(Root);
        errdefer self.allocator.destroy(root);
        root.* = .{ .node = null, .version = self.next_version };
        try self.roots.append(self.allocator, root);
        self.next_version += 1;
        return root;
    }

    pub fn apply(self: *Engine, parent: *const Root, updates: []const Entry) !*Root {
        if (updates.len > max_updates) return error.UpdateLimit;
        try validateUnique(updates, self.allocator);

        var current = parent.node;
        var owns_current = false;
        errdefer if (owns_current) self.releaseNode(current.?);

        for (updates) |update| {
            const next = try self.replace(current, update.key, if (update.tombstone) null else update.value, 0);
            if (owns_current) self.releaseNode(current.?);
            current = next;
            owns_current = true;
        }

        const root = try self.allocator.create(Root);
        if (!owns_current) {
            self.retain(current);
        }
        root.* = .{ .node = current, .version = self.next_version };
        owns_current = false;
        errdefer {
            self.releaseNode(root.node.?);
            self.allocator.destroy(root);
        }
        try self.roots.append(self.allocator, root);
        self.next_version += 1;
        return root;
    }

    pub fn release(self: *Engine, root: *Root) void {
        if (!root.active) return;
        root.active = false;
        if (root.node) |node| self.releaseNode(node);
        root.node = null;
    }

    pub fn get(root: *const Root, metadata_key: Key) ?u64 {
        var node = root.node;
        for (0..128) |depth| {
            node = (node orelse return null).children[bit(metadata_key, depth)];
        }
        return (node orelse return null).value;
    }

    pub fn nodeCount(self: *const Engine) usize {
        return self.current_nodes;
    }

    pub fn peakNodeCount(self: *const Engine) usize {
        return self.peak_nodes;
    }

    fn replace(self: *Engine, old: ?*Node, metadata_key: Key, value: ?u64, depth: usize) !*Node {
        const node = try self.allocator.create(Node);
        self.current_nodes += 1;
        self.peak_nodes = @max(self.peak_nodes, self.current_nodes);
        errdefer self.releaseNode(node);

        node.* = if (old) |previous| previous.* else .{};
        node.refs = 1;
        if (old) |previous| {
            self.retain(previous.children[0]);
            self.retain(previous.children[1]);
        }
        if (depth == 128) {
            node.value = value;
        } else {
            const index = bit(metadata_key, depth);
            const child = try self.replace(node.children[index], metadata_key, value, depth + 1);
            if (node.children[index]) |old_child| self.releaseNode(old_child);
            node.children[index] = child;
        }
        return node;
    }

    fn retain(_: *Engine, node: ?*Node) void {
        if (node) |item| item.refs += 1;
    }

    fn releaseNode(self: *Engine, node: *Node) void {
        std.debug.assert(node.refs > 0);
        node.refs -= 1;
        if (node.refs != 0) return;
        const left = node.children[0];
        const right = node.children[1];
        self.current_nodes -= 1;
        self.allocator.destroy(node);
        if (left) |child| self.releaseNode(child);
        if (right) |child| self.releaseNode(child);
    }
};

fn bit(metadata_key: Key, depth: usize) usize {
    return (metadata_key[depth / 8] >> @as(u3, @intCast(7 - depth % 8))) & 1;
}

fn validateUnique(updates: []const Entry, allocator: std.mem.Allocator) !void {
    var keys = std.AutoHashMap(Key, void).init(allocator);
    defer keys.deinit();
    for (updates) |update| {
        const entry = try keys.getOrPut(update.key);
        if (entry.found_existing) return error.DuplicateKey;
    }
}

fn keyFor(value: u8) Key {
    var result: Key = @splat(0);
    result[15] = value;
    return result;
}

test "reclamation preserves old roots and releases unshared nodes" {
    var engine = Engine.init(std.testing.allocator);
    defer engine.deinit();
    const empty = try engine.empty();
    const first = try engine.apply(empty, &.{.{ .key = keyFor(1), .value = 10 }});
    const second = try engine.apply(first, &.{.{ .key = keyFor(2), .value = 20 }});
    try std.testing.expectEqual(@as(?u64, 10), Engine.get(first, keyFor(1)));
    try std.testing.expectEqual(@as(?u64, 20), Engine.get(second, keyFor(2)));
    const before = engine.nodeCount();
    engine.release(first);
    try std.testing.expect(engine.nodeCount() < before);
    try std.testing.expectEqual(@as(?u64, 10), Engine.get(second, keyFor(1)));
    engine.release(empty);
    engine.release(second);
    try std.testing.expectEqual(@as(usize, 0), engine.nodeCount());
}

test "reclamation rejects duplicate batches without publication" {
    var engine = Engine.init(std.testing.allocator);
    defer engine.deinit();
    const empty = try engine.empty();
    const before_nodes = engine.nodeCount();
    try std.testing.expectError(error.DuplicateKey, engine.apply(empty, &.{
        .{ .key = keyFor(3), .value = 1 },
        .{ .key = keyFor(3), .value = 2 },
    }));
    try std.testing.expectEqual(before_nodes, engine.nodeCount());
    try std.testing.expectEqual(@as(?u64, null), Engine.get(empty, keyFor(3)));
}

test "reclamation matches a randomized bounded reference map" {
    var engine = Engine.init(std.testing.allocator);
    defer engine.deinit();
    var root = try engine.empty();
    var expected: [32]?u64 = undefined;
    @memset(&expected, null);
    var prng = std.Random.DefaultPrng.init(0x4b4f4b4f42);
    const random = prng.random();
    for (0..128) |i| {
        const index = random.uintLessThan(usize, expected.len);
        const value: u64 = @intCast(1000 + i);
        const update = [_]Entry{.{ .key = keyFor(@intCast(index)), .value = value }};
        const next = try engine.apply(root, &update);
        engine.release(root);
        root = next;
        expected[index] = value;
        for (expected, 0..) |want, check| {
            const got = Engine.get(root, keyFor(@intCast(check)));
            if (want) |value_expected| {
                try std.testing.expectEqual(value_expected, got);
            } else {
                try std.testing.expectEqual(@as(?u64, null), got);
            }
        }
    }
    engine.release(root);
    try std.testing.expectEqual(@as(usize, 0), engine.nodeCount());
}

fn allocationFailureScenario(allocator: std.mem.Allocator) !void {
    var engine = Engine.init(allocator);
    defer engine.deinit();
    const empty = try engine.empty();
    const updates = [_]Entry{
        .{ .key = keyFor(11), .value = 1 },
        .{ .key = keyFor(12), .value = 2 },
    };
    const root = try engine.apply(empty, &updates);
    engine.release(empty);
    engine.release(root);
    try std.testing.expectEqual(@as(usize, 0), engine.nodeCount());
}

test "reclamation rolls back every injected allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, allocationFailureScenario, .{});
}
