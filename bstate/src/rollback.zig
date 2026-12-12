const std = @import("std");
const fs = @import("filesystem.zig");
const manifest = @import("manifest.zig");
const runtime = @import("runtime.zig");
const loader = @import("state_load.zig");

pub fn verifyWorkspace(a: std.mem.Allocator, io: std.Io, root: []const u8, expected: manifest.Manifest) !void {
    try expected.validate();
    const keys = try fs.inventory(a, io, root);
    defer fs.freeInventory(a, keys);
    if (keys.len != expected.entries.len) return error.WorkspaceConflict;
    for (keys, expected.entries) |key, entry| {
        if (!std.mem.eql(u8, key, entry.key)) return error.WorkspaceConflict;
        const path = try std.fs.path.join(a, &.{root, key});
        defer a.free(path);
        const digest = std.fmt.bytesToHex(try fs.hashFile(io, path), .lower);
        if (!std.ascii.eqlIgnoreCase(&digest, entry.sha256)) return error.WorkspaceConflict;
    }
}

/// Non-mutating rollback preflight; requires a trusted quiescent workspace.
pub fn preview(a: std.mem.Allocator, io: std.Io, rt: *runtime.Runtime, root: []const u8, expected: []const u8, target: []const u8) !usize {
    const before = try loader.load(a, rt, expected);
    defer before.deinit();
    const after = try loader.load(a, rt, target);
    defer after.deinit();
    try verifyWorkspace(a, io, root, before.value);
    const changes = try @import("diff.zig").compare(a, before.value, after.value);
    defer a.free(changes);
    return changes.len;
}
