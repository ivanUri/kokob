const std = @import("std");
const delta = @import("delta.zig");
const wire = @import("delta_wire.zig");
const A = std.mem.Allocator;
pub const Candidate = struct { bytes: []const u8, full: bool };
pub const Choice = union(enum) {
    raw,
    compressed,
    delta_wire: []u8,
    pub fn deinit(self: Choice,a: A) void {
        switch (self) { .delta_wire => |b| a.free(b), else => {} }
    }
};
/// Caller supplies the actual compressed payload cost including codec overhead.
/// Candidate list is bounded; only independent full bases are accepted.
pub fn choose(a: A,target: []const u8,compressed_cost: ?usize,candidates: []const Candidate,min_savings: usize) !Choice {
    if (target.len > delta.max_bytes or candidates.len > 8) return error.Limit;
    var best: Choice = .raw;
    var cost = target.len;
    if (compressed_cost) |c| {
        if (c < cost) { best = .compressed; cost = c; }
    }
    errdefer best.deinit(a);
    for (candidates) |c| {
        if (!c.full or c.bytes.len > delta.max_bytes) continue;
        if (std.mem.eql(u8,c.bytes,target)) continue; // exact dedup belongs to caller
        const encoded = try wire.encode(a,c.bytes,target);
        if (encoded.len < cost and cost-encoded.len >= min_savings) {
            best.deinit(a);
            best = .{ .delta_wire = encoded };
            cost = encoded.len;
        } else a.free(encoded);
    }
    return best;
}
pub const Record = struct { id: delta.Digest, base: ?delta.Digest = null };
/// Read-only retention closure for depth-one delta records.
/// Caller supplies canonical physical inventory; duplicates and missing bases fail closed.
pub fn retain(a: A, records: []const Record, roots: []const delta.Digest) !std.AutoHashMap(delta.Digest,void) {
    if (records.len > 1048576 or roots.len > 1048576) return error.Limit;
    var index = std.AutoHashMap(delta.Digest,?delta.Digest).init(a);
    defer index.deinit();
    for (records) |r| {
        const e = try index.getOrPut(r.id);
        if (e.found_existing) return error.DuplicateRecord;
        e.value_ptr.* = r.base;
    }
    var live = std.AutoHashMap(delta.Digest,void).init(a);
    errdefer live.deinit();
    for (roots) |id| {
        const base = index.get(id) orelse return error.MissingRecord;
        try live.put(id,{});
        if (base) |b| {
            const parent = index.get(b) orelse return error.MissingBase;
            if (parent != null) return error.DeltaChain;
            try live.put(b,{});
        }
    }
    return live;
}
test "retention includes otherwise unreachable full base" {
    const a = std.testing.allocator;
    const b = delta.digest("base");
    const t = delta.digest("target");
    var live = try retain(a,&.{.{.id=b},.{.id=t,.base=b}},&.{t});
    defer live.deinit();
    try std.testing.expectEqual(@as(u32,2),live.count());
    try std.testing.expectError(error.MissingBase,retain(a,&.{.{.id=t,.base=b}},&.{t}));
    try std.testing.expectError(error.DeltaChain,retain(a,&.{.{.id=t,.base=b},.{.id=b,.base=t}},&.{t}));
}
test "adaptive policy respects compressed cost" {
    const a = std.testing.allocator;
    var base: [512]u8 = undefined;
    @memset(&base, 'a');
    var target: [512]u8 = undefined;
    @memset(target[0..511], 'a');
    target[511] = 'b';
    const candidates = [_]Candidate{.{.bytes=&base,.full=true}};
    const c = try choose(a,&target,10,&candidates,8);
    defer c.deinit(a);
    try std.testing.expect(c == .compressed);
    const d = try choose(a,&target,null,&candidates,8);
    defer d.deinit(a);
    try std.testing.expect(d == .delta_wire);
}
