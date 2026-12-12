const std = @import("std");
/// Arena-owned immutable binary radix trie for 128-bit metadata identities.
/// All roots share the arena lifetime. Prototype: no per-root reclamation.
pub fn Map(comptime V: type) type {
    return struct {
        const Self = @This();
        pub const Node = struct {
            children: [2]?*const Node = .{null, null},
            value: ?V = null,
        };
        allocator: std.mem.Allocator,
        root: ?*const Node = null,
        fn bit(key: [16]u8, depth: usize) usize {
            return (key[depth / 8] >> @as(u3, @intCast(7 - depth % 8))) & 1;
        }
        pub fn get(self: Self, key: [16]u8) ?V {
            var node = self.root;
            for (0..128) |d| node = (node orelse return null).children[bit(key,d)];
            return (node orelse return null).value;
        }
        fn replace(a: std.mem.Allocator, old: ?*const Node, key: [16]u8, depth: usize, value: V) !*const Node {
            const n = try a.create(Node);
            n.* = if (old) |p| p.* else .{};
            if (depth == 128) n.value = value else {
                const i = bit(key,depth);
                n.children[i] = try replace(a,n.children[i],key,depth+1,value);
            }
            return n;
        }
        pub fn put(self: Self, key: [16]u8, value: V) !Self {
            return .{ .allocator = self.allocator, .root = try replace(self.allocator,self.root,key,0,value) };
        }
    };
}
test "immutable roots retain old values and share untouched branches" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const M = Map(u64);
    const empty: M = .{ .allocator = arena.allocator() };
    const a: [16]u8 = @splat(0);
    const b: [16]u8 = @splat(255);
    const one = try empty.put(a,1);
    const two = try one.put(b,2);
    const three = try two.put(a,3);
    try std.testing.expectEqual(@as(?u64,1),two.get(a));
    try std.testing.expectEqual(@as(?u64,3),three.get(a));
    try std.testing.expectEqual(@as(?u64,2),three.get(b));
    try std.testing.expect(two.root.?.children[1] == three.root.?.children[1]);
    try std.testing.expect(empty.get(a) == null);
}
