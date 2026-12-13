const std = @import("std");

const external = [_][]const u8{ "std", "builtin", "build_options" };

fn isExternal(name: []const u8) bool {
    for (external) |value| if (std.mem.eql(u8, value, name)) return true;
    return false;
}

fn hasImport(source: []const u8, name: []const u8) bool {
    var offset: usize = 0;
    while (std.mem.indexOfPos(u8, source, offset, "@import")) |at| {
        const open = std.mem.indexOfPos(u8, source, at, "(") orelse break;
        const first = std.mem.indexOfPos(u8, source, open, "\"") orelse break;
        const start = first + 1;
        const end = std.mem.indexOfPos(u8, source, start, "\"") orelse break;
        if (std.mem.eql(u8, source[start..end], name)) return true;
        offset = end + 1;
    }
    return false;
}

fn addViolation(a: std.mem.Allocator, violations: *std.ArrayList([]const u8), message: []const u8) !void {
    try violations.append(a, try a.dupe(u8, message));
}

fn checkFile(
    a: std.mem.Allocator,
    io: std.Io,
    root: []const u8,
    path: []const u8,
    app: bool,
    violations: *std.ArrayList([]const u8),
) !void {
    const source = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(8 * 1024 * 1024));
    defer a.free(source);
    var offset: usize = 0;
    while (std.mem.indexOfPos(u8, source, offset, "@import")) |at| {
        const open = std.mem.indexOfPos(u8, source, at, "(") orelse break;
        const first = std.mem.indexOfPos(u8, source, open, "\"") orelse break;
        const start = first + 1;
        const end = std.mem.indexOfPos(u8, source, start, "\"") orelse break;
        const name = source[start..end];
        offset = end + 1;
        if (isExternal(name)) continue;
        const lower_path = try a.dupe(u8, path);
        defer a.free(lower_path);
        _ = std.ascii.lowerString(lower_path, path);
        const research = std.mem.indexOf(u8, lower_path, "research") != null or
            std.mem.indexOf(u8, lower_path, "bench") != null;
        if (research and
            ((name.len == 7 and std.mem.eql(u8, name, "chunker")) or
                (name.len == 20 and std.mem.eql(u8, name, "metadata_reclamation")))) continue;
        if (app and std.mem.eql(u8, name, "kokob")) continue;
        const parent = std.fs.path.dirname(path) orelse ".";
        const target = try std.fs.path.resolve(a, &.{ parent, name });
        defer a.free(target);
        if (!std.fs.path.isAbsolute(target) or !std.mem.startsWith(u8, target, root)) {
            try addViolation(a, violations, path);
            continue;
        }
        var file = std.Io.Dir.cwd().openFile(io, target, .{ .follow_symlinks = false }) catch {
            try addViolation(a, violations, path);
            continue;
        };
        file.close(io);
    }
}

fn walk(
    a: std.mem.Allocator,
    io: std.Io,
    root: []const u8,
    path: []const u8,
    app: bool,
    violations: *std.ArrayList([]const u8),
) !void {
    var dir = try std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true, .follow_symlinks = false });
    defer dir.close(io);
    var iterator = dir.iterate();
    while (try iterator.next(io)) |entry| {
        const child = try std.fs.path.join(a, &.{ path, entry.name });
        defer a.free(child);
        switch (entry.kind) {
            .directory => try walk(a, io, root, child, app, violations),
            .file => if (std.mem.endsWith(u8, entry.name, ".zig") and !(app and std.mem.eql(u8, entry.name, "build.zig")))
                try checkFile(a, io, root, child, app, violations),
            else => {},
        }
    }
}

pub fn main(init: std.process.Init) !void {
    const root = try std.process.currentPathAlloc(init.io, init.gpa);
    defer init.gpa.free(root);
    var violations: std.ArrayList([]const u8) = .empty;
    defer {
        for (violations.items) |item| init.gpa.free(item);
        violations.deinit(init.gpa);
    }
    const build = try std.Io.Dir.cwd().readFileAlloc(init.io, "build.zig", init.gpa, .limited(2 * 1024 * 1024));
    defer init.gpa.free(build);
    if (std.mem.indexOf(u8, build, "bstate") != null or std.mem.indexOf(u8, build, "BSTATE") != null)
        try addViolation(init.gpa, &violations, "build.zig");
    const src = try std.fs.path.join(init.gpa, &.{ root, "src" });
    defer init.gpa.free(src);
    const app = try std.fs.path.join(init.gpa, &.{ root, "bstate" });
    defer init.gpa.free(app);
    try walk(init.gpa, init.io, src, src, false, &violations);
    if (std.Io.Dir.cwd().openDir(init.io, app, .{}) catch null) |dir| {
        dir.close(init.io);
        try walk(init.gpa, init.io, app, app, true, &violations);
    }
    for (violations.items) |item| try std.Io.File.stderr().writeStreamingAll(init.io, item);
    const line = try std.fmt.allocPrint(init.gpa, "Architecture boundary violations: {d}\n", .{violations.items.len});
    defer init.gpa.free(line);
    try std.Io.File.stdout().writeStreamingAll(init.io, line);
    if (violations.items.len != 0) std.process.exit(1);
}
