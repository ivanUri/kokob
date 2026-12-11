const std = @import("std");
const Allocator = std.mem.Allocator;
const cwd = std.fs.cwd();
const layout = @import("layout.zig");
const manifest = @import("manifest.zig");
const key = @import("../core/key.zig");

pub fn create(allocator: Allocator, root: []const u8, name: []const u8) !void {
    if (!key.isSafeName(name)) return error.InvalidSnapshotName;
    const source = try manifest.read(allocator, root, "state/working.manifest");
    defer allocator.free(source);
    const target = try std.fmt.allocPrint(allocator, "{s}/snapshots/{s}.manifest", .{ root, name });
    defer allocator.free(target);
    try cwd.writeFile(.{ .sub_path = target, .data = source, .flags = .{ .exclusive = true } });
}

pub fn read(allocator: Allocator, root: []const u8, name: []const u8) ![]u8 {
    if (!key.isSafeName(name)) return error.InvalidSnapshotName;
    const relative = try std.fmt.allocPrint(allocator, "snapshots/{s}.manifest", .{name});
    defer allocator.free(relative);
    const p = try layout.path(allocator, root, relative);
    defer allocator.free(p);
    // A missing snapshot must be an error, never an empty manifest.
    return cwd.readFileAlloc(allocator, p, manifest.max_manifest_bytes);
}

pub fn restore(allocator: Allocator, root: []const u8, name: []const u8) !void {
    const data = try read(allocator, root, name);
    defer allocator.free(data);
    try manifest.write(root, "state/working.manifest", data);
}

pub fn list(allocator: Allocator, root: []const u8) !void {
    const dir_path = try layout.path(allocator, root, "snapshots");
    defer allocator.free(dir_path);
    var dir = try cwd.openDir(dir_path, .{ .iterate = true });
    defer dir.close();
    var iterator = dir.iterate();
    while (try iterator.next()) |entry| {
        if (entry.kind == .file and std.mem.endsWith(u8, entry.name, ".manifest")) {
            std.debug.print("{s}\n", .{entry.name[0 .. entry.name.len - ".manifest".len]});
        }
    }
}
