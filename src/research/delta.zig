const std = @import("std");
const A = std.mem.Allocator;
pub const max_bytes = 4 * 1024 * 1024;
pub const Digest = [32]u8;
pub fn digest(bytes: []const u8) Digest {
    var out: Digest = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes,&out,.{});
    return out;
}
/// Prefix/suffix similarity candidate; no unbounded search or chain.
pub const Delta = struct {
    base: Digest,
    target: Digest,
    prefix: usize,
    suffix: usize,
    middle: []u8,
    pub fn deinit(self: Delta,a: A) void { a.free(self.middle); }
    pub fn encodedCost(self: Delta) usize { return 80 + self.middle.len; }
};
pub fn encode(a: A, base: []const u8, target: []const u8) !Delta {
    if (base.len > max_bytes or target.len > max_bytes) return error.DeltaLimit;
    var p: usize = 0;
    const limit = @min(base.len,target.len);
    while (p < limit and base[p] == target[p]) : (p += 1) {}
    var s: usize = 0;
    while (s < limit-p and base[base.len-1-s] == target[target.len-1-s]) : (s += 1) {}
    return .{ .base = digest(base), .target = digest(target), .prefix = p, .suffix = s, .middle = try a.dupe(u8,target[p..target.len-s]) };
}
pub fn decode(a: A, base: []const u8, d: Delta) ![]u8 {
    if (base.len > max_bytes or d.middle.len > max_bytes) return error.DeltaLimit;
    if (!std.mem.eql(u8,&digest(base),&d.base)) return error.InvalidBase;
    if (d.prefix > base.len or d.suffix > base.len-d.prefix) return error.InvalidDelta;
    if (d.prefix + d.suffix > max_bytes or d.middle.len > max_bytes-d.prefix-d.suffix) return error.DeltaLimit;
    const out = try std.mem.concat(a,u8,&.{base[0..d.prefix],d.middle,base[base.len-d.suffix..]});
    errdefer a.free(out);
    if (!std.mem.eql(u8,&digest(out),&d.target)) return error.InvalidTarget;
    return out;
}
/// Compare complete encoded costs supplied by the caller, not raw lengths alone.
pub fn worthwhile(d: Delta, best_full_cost: usize, min_savings: usize) bool {
    return d.encodedCost() < best_full_cost and best_full_cost-d.encodedCost() >= min_savings;
}
test "delta authenticates base and target and bounds ranges" {
    const a = std.testing.allocator;
    const d = try encode(a,"abcXYZdef","abc1234def");
    defer d.deinit(a);
    const out = try decode(a,"abcXYZdef",d); defer a.free(out);
    try std.testing.expectEqualStrings("abc1234def",out);
    try std.testing.expectError(error.InvalidBase,decode(a,"abc000def",d));
    var bad = d; bad.prefix = 100;
    try std.testing.expectError(error.InvalidDelta,decode(a,"abcXYZdef",bad));
    bad = d; bad.target = @splat(0);
    try std.testing.expectError(error.InvalidTarget,decode(a,"abcXYZdef",bad));
}

pub const Candidate = struct { bytes: []const u8, is_full: bool };
/// Bounded search; only independent full bases are admissible.
pub fn choose(a: A, candidates: []const Candidate, target: []const u8, full_cost: usize, savings: usize) !?Delta {
    if (candidates.len > 8) return error.CandidateLimit;
    var best: ?Delta = null;
    errdefer if (best) |d| d.deinit(a);
    for (candidates) |c| {
        if (!c.is_full) continue;
        const d = try encode(a,c.bytes,target);
        if (worthwhile(d,full_cost,savings) and (best == null or d.encodedCost() < best.?.encodedCost())) {
            if (best) |old| old.deinit(a);
            best = d;
        } else d.deinit(a);
    }
    return best;
}
test "candidate selection rejects dependent bases" {
    const a = std.testing.allocator;
    var base: [256]u8 = undefined;
    @memset(&base, 'a');
    var target: [256]u8 = undefined;
    @memset(target[0..255], 'a');
    target[255] = 'b';
    try std.testing.expect((try choose(a,&.{.{.bytes=&base,.is_full=false}},&target,256,16)) == null);
    const d = (try choose(a,&.{.{.bytes=&base,.is_full=true}},&target,256,16)).?;
    defer d.deinit(a);
    try std.testing.expect(d.encodedCost() < 256);
}
