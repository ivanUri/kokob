const std = @import("std");
const runtime = @import("runtime.zig");
const journal = @import("journal.zig");
const dispatcher = @import("dispatcher.zig");

/// Backend supplies immutable staged before-image and its verified digest.
/// Backend must hold exclusive mutation coordination until this returns.
/// Any error after intent publication requires reconciliation before further writes.
pub fn execute(
    a: std.mem.Allocator,
    rt: *runtime.Runtime,
    dir: c_int,
    id: []const u8,
    key: []const u8,
    staged: []const u8,
    before_sha256: []const u8,
    kind: dispatcher.Kind,
    backend: anytype,
) !void {
    try runtime.validateKey(key);
    if (id.len != 32 or before_sha256.len != 64) return error.InvalidIdentity;
    for (id) |c| if (!std.ascii.isHex(c)) return error.InvalidIdentity;
    for (before_sha256) |c| if (!std.ascii.isHex(c)) return error.InvalidIdentity;
    const final = try std.fmt.allocPrintSentinel(a, "{s}.json", .{id}, 0);
    defer a.free(final);
    const prepare = try std.fmt.allocPrintSentinel(a, "{s}.prepare.tmp", .{id}, 0);
    defer a.free(prepare);
    const complete = try std.fmt.allocPrintSentinel(a, "{s}.complete.tmp", .{id}, 0);
    defer a.free(complete);
    var op: dispatcher.Operation = .{ .kind = kind };
    const revision = try rt.capture(key, staged);
    try op.advance(.captured);
    const hex = std.fmt.bytesToHex(revision.bytes, .lower);
    var record: journal.Record = .{
        .id = id, .path = key, .kind = kind, .revision = &hex,
        .before_sha256 = before_sha256, .phase = .prepared,
    };
    // Caller must fence the backend on any uncertain publication failure.
    errdefer backend.fence();
    try journal.publish(a, dir, record, prepare, final);
    try op.advance(.prepared);
    if (!op.mayMutate()) return error.InvalidTransition;
    try backend.verifyBefore(before_sha256);
    try backend.apply();
    try op.advance(.applied);
    try backend.sync();
    try op.advance(.durable);
    const after = std.fmt.bytesToHex(try backend.afterDigest(), .lower);
    record.after_sha256 = &after;
    record.phase = .completed;
    try journal.publish(a, dir, record, complete, final);
    try op.advance(.completed);
}
