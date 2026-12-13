const std = @import("std");

/// SE17 prototype: bounded dependency closure for immutable records. The
/// closure is read-only and has no authority to retire physical storage.
pub const Digest = [32]u8;
pub const Record = struct { id: Digest, dependencies: []const Digest };
pub const max_depth = 8;

const Context = struct {
    allocator: std.mem.Allocator,
    records: []const Record,
    index: *const std.AutoHashMap(Digest, usize),
    colors: *std.AutoHashMap(Digest, u8),
    live: *std.ArrayList(Digest),
};

fn visit(ctx: *Context, id: Digest, depth: usize) !void {
    if (depth > max_depth) return error.DependencyDepthLimit;
    const state = ctx.colors.get(id) orelse 0;
    if (state == 1) return error.DependencyCycle;
    if (state == 2) return;
    const index = ctx.index.get(id) orelse return error.MissingDependency;
    try ctx.colors.put(id, 1);
    for (ctx.records[index].dependencies) |dependency| try visit(ctx, dependency, depth + 1);
    try ctx.colors.put(id, 2);
    try ctx.live.append(ctx.allocator, id);
}

pub fn closure(a: std.mem.Allocator, records: []const Record, roots: []const Digest) ![]Digest {
    if (records.len > 65_536 or roots.len > 65_536) return error.Limit;
    var index = std.AutoHashMap(Digest, usize).init(a);
    defer index.deinit();
    for (records, 0..) |record, i| {
        const entry = try index.getOrPut(record.id);
        if (entry.found_existing) return error.DuplicateRecord;
        entry.value_ptr.* = i;
    }
    var colors = std.AutoHashMap(Digest, u8).init(a);
    defer colors.deinit();
    var live: std.ArrayList(Digest) = .empty;
    errdefer live.deinit(a);
    var ctx = Context{ .allocator = a, .records = records, .index = &index, .colors = &colors, .live = &live };
    for (roots) |root| try visit(&ctx, root, 0);
    std.mem.sort(Digest, live.items, {}, lessDigest);
    return live.toOwnedSlice(a);
}

fn lessDigest(_: void, left: Digest, right: Digest) bool {
    return std.mem.order(u8, left[0..], right[0..]) == .lt;
}

test "dependency closure retains full bases and shared dependencies once" {
    const base: Digest = @splat(1);
    const left: Digest = @splat(2);
    const right: Digest = @splat(3);
    const records = [_]Record{
        .{ .id = base, .dependencies = &.{} },
        .{ .id = left, .dependencies = &.{base} },
        .{ .id = right, .dependencies = &.{base} },
    };
    const result = try closure(std.testing.allocator, &records, &.{ left, right });
    defer std.testing.allocator.free(result);
    try std.testing.expectEqual(@as(usize, 3), result.len);
}

test "dependency closure rejects cycles" {
    const a: Digest = @splat(1);
    const b: Digest = @splat(2);
    const records = [_]Record{ .{ .id = a, .dependencies = &.{b} }, .{ .id = b, .dependencies = &.{a} } };
    try std.testing.expectError(error.DependencyCycle, closure(std.testing.allocator, &records, &.{a}));
}

test "dependency closure rejects missing and over-depth dependencies" {
    const root: Digest = @splat(1);
    const missing: Digest = @splat(2);
    const records = [_]Record{.{ .id = root, .dependencies = &.{missing} }};
    try std.testing.expectError(error.MissingDependency, closure(std.testing.allocator, &records, &.{root}));

    var deep: [max_depth + 2]Digest = undefined;
    var deep_records: [max_depth + 2]Record = undefined;
    for (&deep, 0..) |*id, i| {
        id.* = @splat(@intCast(i + 10));
        deep_records[i] = .{ .id = id.*, .dependencies = if (i + 1 < deep.len) deep[i + 1 .. i + 2] else &.{} };
    }
    try std.testing.expectError(error.DependencyDepthLimit, closure(std.testing.allocator, &deep_records, &.{deep[0]}));
}

test "dependency closure output is canonical across record order" {
    const base: Digest = @splat(1);
    const left: Digest = @splat(2);
    const right: Digest = @splat(3);
    const records = [_]Record{
        .{ .id = right, .dependencies = &.{base} },
        .{ .id = base, .dependencies = &.{} },
        .{ .id = left, .dependencies = &.{base} },
    };
    const result = try closure(std.testing.allocator, &records, &.{ right, left });
    defer std.testing.allocator.free(result);
    try std.testing.expectEqual(@as(usize, 3), result.len);
    try std.testing.expectEqual(base, result[0]);
    try std.testing.expectEqual(left, result[1]);
    try std.testing.expectEqual(right, result[2]);
}
