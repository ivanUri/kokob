const std = @import("std");
const rollback = @import("rollback.zig");
const manifest = @import("manifest.zig");

pub const State = enum { unchanged, target_present, ambiguous, conflict };

fn matches(a: std.mem.Allocator, io: std.Io, root: []const u8, state: manifest.Manifest) !bool {
    rollback.verifyWorkspace(a, io, root, state) catch |err| switch (err) {
        error.WorkspaceConflict => return false,
        else => return err,
    };
    return true;
}

pub fn classify(a: std.mem.Allocator, io: std.Io, root: []const u8, before: manifest.Manifest, after: manifest.Manifest) !State {
    const old = try matches(a, io, root, before);
    const new = try matches(a, io, root, after);
    if (old and new) return .ambiguous;
    if (old) return .unchanged;
    if (new) return .target_present;
    return .conflict;
}
