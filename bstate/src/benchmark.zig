const std = @import("std");
const runtime = @import("runtime.zig");
const filesystem = @import("filesystem.zig");
const loader = @import("state_load.zig");
const manifest = @import("manifest.zig");
const diff_mod = @import("diff.zig");

fn option(args: []const []const u8, name: []const u8, default: []const u8) []const u8 {
    for (args, 0..) |arg, i| {
        if (std.mem.eql(u8, arg, name) and i + 1 < args.len) return args[i + 1];
    }
    return default;
}

fn defaultRoot(a: std.mem.Allocator, init: std.process.Init, prefix: []const u8) ![]u8 {
    const key = if (comptime @import("builtin").os.tag == .windows) "TEMP" else "TMPDIR";
    const base = init.minimal.environ.getAlloc(init.gpa, key) catch try init.gpa.dupe(u8, ".zig-cache/tmp");
    defer init.gpa.free(base);
    const name = try std.fmt.allocPrint(a, "{s}-{x}", .{ prefix, std.Io.Clock.awake.now(init.io).nanoseconds });
    defer a.free(name);
    return std.fs.path.join(a, &.{ base, name });
}

fn number(args: []const []const u8, name: []const u8, default: usize) !usize {
    return std.fmt.parseInt(usize, option(args, name, ""), 10) catch if (std.mem.eql(u8, option(args, name, ""), "")) default else error.InvalidArguments;
}

fn writeFile(a: std.mem.Allocator, io: std.Io, path: []const u8, data: []const u8) !void {
    _ = a;
    const file = try std.Io.Dir.cwd().createFile(io, path, .{ .truncate = true });
    defer file.close(io);
    try file.writeStreamingAll(io, data);
    try file.sync(io);
}

fn capture(
    a: std.mem.Allocator,
    io: std.Io,
    rt: *runtime.Runtime,
    name: []const u8,
    workspace: []const u8,
    stage: []const u8,
    base: ?[]const u8,
) !void {
    var parsed: ?std.json.Parsed(manifest.Manifest) = null;
    defer if (parsed) |value| value.deinit();
    if (base) |snapshot| parsed = try loader.load(a, rt, snapshot);
    _ = try filesystem.captureQuiescentWithBase(a, io, rt, name, workspace, stage, if (parsed) |value| value.value else null);
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const files = try number(args, "--files", 100);
    const bytes = try number(args, "--bytes", 4096);
    const rounds = try number(args, "--rounds", 3);
    if (files == 0 or files > manifest.max_entries or bytes == 0 or bytes > 1024 * 1024 or rounds == 0 or rounds > 20) return error.InvalidArguments;

    const root = if (std.mem.eql(u8, option(args, "--root", ""), ""))
        try defaultRoot(init.gpa, init, "kokob-bstate-benchmark")
    else
        try std.fs.path.resolve(init.gpa, &.{option(args, "--root", "")});
    defer init.gpa.free(root);
    const workspace = try std.fmt.allocPrint(init.gpa, "{s}/workspace", .{root});
    defer init.gpa.free(workspace);
    const store = try std.fmt.allocPrint(init.gpa, "{s}/store", .{root});
    defer init.gpa.free(store);
    const stage = try std.fmt.allocPrint(init.gpa, "{s}/stage", .{root});
    defer init.gpa.free(stage);
    const restored = try std.fmt.allocPrint(init.gpa, "{s}/restored", .{root});
    defer init.gpa.free(restored);
    try std.Io.Dir.cwd().createDirPath(init.io, workspace);
    try std.Io.Dir.cwd().createDirPath(init.io, stage);

    var prng = std.Random.DefaultPrng.init(42);
    const random = prng.random();
    const data = try init.gpa.alloc(u8, bytes);
    defer init.gpa.free(data);
    for (0..files) |i| {
        random.bytes(data);
        const path = try std.fmt.allocPrint(init.gpa, "{s}/{d}", .{workspace, i});
        defer init.gpa.free(path);
        try writeFile(init.gpa, init.io, path, data);
    }

    var rt = try runtime.Runtime.open(init.gpa, init.io, store);
    defer rt.close();
    var samples: std.ArrayList(struct { round: usize, seconds: f64, changes: usize, reused_revisions: usize }) = .empty;
    defer samples.deinit(init.gpa);
    var previous: ?[]const u8 = null;
    for (0..rounds) |round| {
        if (round != 0) {
            random.bytes(data);
            const path = try std.fmt.allocPrint(init.gpa, "{s}/{d}", .{workspace, round % files});
            defer init.gpa.free(path);
            try writeFile(init.gpa, init.io, path, data);
        }
        const name = try std.fmt.allocPrint(init.gpa, "round-{d}", .{round});
        defer init.gpa.free(name);
        const start = std.Io.Clock.awake.now(init.io);
        try capture(init.gpa, init.io, &rt, name, workspace, stage, previous);
        const end = std.Io.Clock.awake.now(init.io);
        const current = try loader.load(init.gpa, &rt, name);
        defer current.deinit();
        var changes: usize = 0;
        var reused: usize = 0;
        if (previous) |old_name| {
            const old = try loader.load(init.gpa, &rt, old_name);
            defer old.deinit();
            const rows = try diff_mod.compare(init.gpa, old.value, current.value);
            defer init.gpa.free(rows);
            changes = rows.len;
            for (old.value.entries) |old_entry| {
                for (current.value.entries) |new_entry| {
                    if (std.mem.eql(u8, old_entry.key, new_entry.key) and std.mem.eql(u8, old_entry.revision, new_entry.revision)) reused += 1;
                }
            }
        }
        try samples.append(init.gpa, .{ .round = round, .seconds = @as(f64, @floatFromInt(start.durationTo(end).nanoseconds)) / 1_000_000_000.0, .changes = changes, .reused_revisions = reused });
        if (previous) |old_name| init.gpa.free(old_name);
        previous = try init.gpa.dupe(u8, name);
    }
    defer if (previous) |name| init.gpa.free(name);
    const restore_start = std.Io.Clock.awake.now(init.io);
    try filesystem.restoreFresh(init.gpa, init.io, &rt, previous.?, restored);
    const restore_end = std.Io.Clock.awake.now(init.io);
    const report = try std.json.Stringify.valueAlloc(init.gpa, .{
        .workload = .{ .files = files, .bytes = bytes, .rounds = rounds, .seed = 42, .root = root },
        .samples = samples.items,
        .restore_seconds = @as(f64, @floatFromInt(restore_start.durationTo(restore_end).nanoseconds)) / 1_000_000_000.0,
    }, .{});
    defer init.gpa.free(report);
    try std.Io.File.stdout().writeStreamingAll(init.io, report);
    try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
}
