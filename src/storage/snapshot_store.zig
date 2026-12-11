const std = @import("std");
const Allocator = std.mem.Allocator;
const layout = @import("layout.zig");
const manifest = @import("manifest.zig");
const key = @import("../core/key.zig");

pub fn create(allocator: Allocator, io: std.Io, root: []const u8, name: []const u8) !void {
    if (!key.isSafeName(name)) return error.InvalidSnapshotName;
    const source = try manifest.read(allocator, io, root, "state/working.manifest");
    defer allocator.free(source);
    const target = try allocator.print("{s}/snapshots/{s}.manifest", .{ root, name });
    defer allocator.free(target);
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = target,
        .data = source,
        .flags = .{ .exclusive = true },
    });
}

pub fn read(allocator: Allocator, io: std.Io, root: []const u8, name: []const u8) ![]u8 {
    if (!key.isSafeName(name)) return error.InvalidSnapshotName;
    const relative = try allocator.print("snapshots/{s}.manifest", .{name});
    defer allocator.free(relative);
    const p = try layout.path(allocator, root, relative);
    defer allocator.free(p);
    return try std.Io.Dir.cwd().readFileAlloc(io, p, allocator, .limited(manifest.max_manifest_bytes));
}

pub fn restore(allocator: Allocator, io: std.Io, root: []const u8, name: []const u8) !void {
    const data = try read(allocator, io, root, name);
    defer allocator.free(data);
    try manifest.write(allocator, io, root, "state/working.manifest", data);
}

pub fn list(allocator: Allocator, io: std.Io, root: []const u8) !void {
    const dir_path = try layout.path(allocator, root, "snapshots");
    defer allocator.free(dir_path);
    var dir = try std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true });
    defer dir.close(io);
    var iterator = dir.iterate();
    while (try iterator.next(io)) |entry| {
        if (entry.kind == .file and std.mem.endsWith(u8, entry.name, ".manifest")) {
            std.debug.print("{s}\n", .{entry.name[0 .. entry.name.len - ".manifest".len]});
        }
    }
}
