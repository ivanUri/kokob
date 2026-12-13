const std = @import("std");
const runtime = @import("runtime.zig");
const filesystem = @import("filesystem.zig");
const loader = @import("state_load.zig");
const manifest = @import("manifest.zig");

fn option(args: []const []const u8, name: []const u8, default: []const u8) []const u8 {
    for (args, 0..) |arg, i| {
        if (std.mem.eql(u8, arg, name) and i + 1 < args.len) return args[i + 1];
    }
    return default;
}

fn number(args: []const []const u8, name: []const u8, default: usize) !usize {
    const value = option(args, name, "");
    return std.fmt.parseInt(usize, value, 10) catch if (value.len == 0) default else error.InvalidArguments;
}

fn writeFile(io: std.Io, path: []const u8, data: []const u8) !void {
    const file = try std.Io.Dir.cwd().createFile(io, path, .{ .truncate = true });
    defer file.close(io);
    try file.writeStreamingAll(io, data);
    try file.sync(io);
}

fn fill(data: []u8, checkpoint: usize, file_index: usize) void {
    for (data, 0..) |*byte, index| {
        byte.* = @intCast((checkpoint * 31 + file_index * 17 + index) % 256);
    }
}

fn lastMutation(checkpoint: usize, file_index: usize, files: usize) usize {
    if (checkpoint <= file_index) return 0;
    return file_index + 1 + (checkpoint - (file_index + 1)) / files * files;
}

fn verifyRestore(
    a: std.mem.Allocator,
    io: std.Io,
    rt: *runtime.Runtime,
    destination: []const u8,
    checkpoint: usize,
    files: usize,
    bytes: usize,
) !void {
    const expected = try a.alloc(u8, bytes);
    defer a.free(expected);
    for (0..files) |file_index| {
        const path = try std.fmt.allocPrint(a, "{s}/{d}", .{ destination, file_index });
        defer a.free(path);
        const actual = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(bytes + 1));
        defer a.free(actual);
        if (actual.len != bytes) return error.RollbackSizeMismatch;
        fill(expected, lastMutation(checkpoint, file_index, files), file_index);
        if (!std.mem.eql(u8, actual, expected)) return error.RollbackContentMismatch;
    }
    _ = rt;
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
    const checkpoints = try number(args, "--checkpoints", 1000);
    const files = try number(args, "--files", 8);
    const bytes = try number(args, "--bytes", 1024);
    const rollback_every = try number(args, "--rollback-every", 100);
    if (checkpoints == 0 or checkpoints > 5000 or files == 0 or files > 128 or bytes == 0 or bytes > 1024 * 1024 or rollback_every == 0 or rollback_every > checkpoints) return error.InvalidArguments;

    const root = if (std.mem.eql(u8, option(args, "--root", ""), ""))
        try std.fmt.allocPrint(init.gpa, "/tmp/kokob-bstate-longrun-{x}", .{std.Io.Clock.awake.now(init.io).nanoseconds})
    else
        try std.fs.path.resolve(init.gpa, &.{option(args, "--root", "")});
    defer init.gpa.free(root);
    const workspace = try std.fmt.allocPrint(init.gpa, "{s}/workspace", .{root});
    defer init.gpa.free(workspace);
    const store = try std.fmt.allocPrint(init.gpa, "{s}/store", .{root});
    defer init.gpa.free(store);
    const stage = try std.fmt.allocPrint(init.gpa, "{s}/stage", .{root});
    defer init.gpa.free(stage);
    try std.Io.Dir.cwd().createDirPath(init.io, workspace);
    try std.Io.Dir.cwd().createDirPath(init.io, stage);

    const data = try init.gpa.alloc(u8, bytes);
    defer init.gpa.free(data);
    for (0..files) |file_index| {
        fill(data, 0, file_index);
        const path = try std.fmt.allocPrint(init.gpa, "{s}/{d}", .{ workspace, file_index });
        defer init.gpa.free(path);
        try writeFile(init.io, path, data);
    }

    var rt = try runtime.Runtime.open(init.gpa, init.io, store);
    defer rt.close();
    var previous: ?[]u8 = null;
    defer if (previous) |name| init.gpa.free(name);
    var verified_rollbacks: usize = 0;
    var rollback_seconds: f64 = 0;
    const start = std.Io.Clock.awake.now(init.io);

    for (1..checkpoints + 1) |checkpoint| {
        const file_index = (checkpoint - 1) % files;
        fill(data, checkpoint, file_index);
        const path = try std.fmt.allocPrint(init.gpa, "{s}/{d}", .{ workspace, file_index });
        defer init.gpa.free(path);
        try writeFile(init.io, path, data);

        const name = try std.fmt.allocPrint(init.gpa, "checkpoint-{d}", .{checkpoint});
        defer init.gpa.free(name);
        try capture(init.gpa, init.io, &rt, name, workspace, stage, previous);
        if (previous) |old| init.gpa.free(old);
        previous = try init.gpa.dupe(u8, name);

        if (checkpoint % rollback_every == 0 or checkpoint == checkpoints) {
            const target = if (checkpoint > rollback_every / 2) checkpoint - rollback_every / 2 else checkpoint;
            const destination = try std.fmt.allocPrint(init.gpa, "{s}/restore-{d}", .{ root, target });
            defer init.gpa.free(destination);
            const rollback_start = std.Io.Clock.awake.now(init.io);
            const target_name = try std.fmt.allocPrint(init.gpa, "checkpoint-{d}", .{target});
            defer init.gpa.free(target_name);
            try filesystem.restoreFresh(init.gpa, init.io, &rt, target_name, destination);
            try verifyRestore(init.gpa, init.io, &rt, destination, target, files, bytes);
            const rollback_end = std.Io.Clock.awake.now(init.io);
            rollback_seconds += @as(f64, @floatFromInt(rollback_start.durationTo(rollback_end).nanoseconds)) / 1_000_000_000.0;
            verified_rollbacks += 1;
        }
    }

    const end = std.Io.Clock.awake.now(init.io);
    const report = try std.json.Stringify.valueAlloc(init.gpa, .{
        .workload = .{ .checkpoints = checkpoints, .files = files, .bytes = bytes, .rollback_every = rollback_every, .root = root },
        .verified_rollbacks = verified_rollbacks,
        .all_reconstructed = true,
        .elapsed_seconds = @as(f64, @floatFromInt(start.durationTo(end).nanoseconds)) / 1_000_000_000.0,
        .rollback_seconds = rollback_seconds,
    }, .{});
    defer init.gpa.free(report);
    try std.Io.File.stdout().writeStreamingAll(init.io, report);
    try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
}
