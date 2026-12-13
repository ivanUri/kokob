const std = @import("std");
const runtime = @import("runtime.zig");
const filesystem = @import("filesystem.zig");
const loader = @import("state_load.zig");
const manifest = @import("manifest.zig");
const diff_mod = @import("diff.zig");
const session_journal = @import("session_journal.zig");

fn argValue(args: []const []const u8, name: []const u8) ![]const u8 {
    for (args, 0..) |arg, i| {
        if (std.mem.eql(u8, arg, name)) {
            if (i + 1 >= args.len) return error.InvalidArguments;
            return args[i + 1];
        }
    }
    return error.InvalidArguments;
}

fn optionalArgValue(args: []const []const u8, name: []const u8) !?[]const u8 {
    for (args, 0..) |arg, i| {
        if (std.mem.eql(u8, arg, name)) {
            if (i + 1 >= args.len) return error.InvalidArguments;
            return args[i + 1];
        }
    }
    return null;
}

fn commandStart(args: []const []const u8) !usize {
    for (args, 0..) |arg, i| if (std.mem.eql(u8, arg, "--")) return i + 1;
    return error.InvalidArguments;
}

fn checkpoint(
    a: std.mem.Allocator,
    io: std.Io,
    rt: *runtime.Runtime,
    name: []const u8,
    workspace: []const u8,
    stage: []const u8,
    base: ?[]const u8,
) !@import("kokob").ids.SnapshotId {
    var parsed: ?std.json.Parsed(manifest.Manifest) = null;
    defer if (parsed) |value| value.deinit();
    if (base) |snapshot| parsed = try loader.load(a, rt, snapshot);
    return filesystem.captureQuiescentWithBase(a, io, rt, name, workspace, stage, if (parsed) |value| value.value else null);
}

fn diffJson(a: std.mem.Allocator, before: manifest.Manifest, after: manifest.Manifest) ![]u8 {
    const rows = try diff_mod.compare(a, before, after);
    defer a.free(rows);
    var added: std.ArrayList([]const u8) = .empty;
    var deleted: std.ArrayList([]const u8) = .empty;
    var modified: std.ArrayList([]const u8) = .empty;
    defer added.deinit(a);
    defer deleted.deinit(a);
    defer modified.deinit(a);
    for (rows) |row| switch (row.kind) {
        .added => try added.append(a, row.key),
        .removed => try deleted.append(a, row.key),
        .modified => try modified.append(a, row.key),
    };
    const a_rows = try added.toOwnedSlice(a);
    defer a.free(a_rows);
    const d_rows = try deleted.toOwnedSlice(a);
    defer a.free(d_rows);
    const m_rows = try modified.toOwnedSlice(a);
    defer a.free(m_rows);
    return std.json.Stringify.valueAlloc(a, .{ .added = a_rows, .deleted = d_rows, .modified = m_rows }, .{});
}

fn durationSeconds(start: std.Io.Timestamp, end: std.Io.Timestamp) f64 {
    return @as(f64, @floatFromInt(start.durationTo(end).nanoseconds)) / 1_000_000_000.0;
}

pub fn run(init: std.process.Init, args: []const []const u8) !u8 {
    const split = try commandStart(args);
    if (split >= args.len) return error.InvalidArguments;
    const report_path = try optionalArgValue(args[0..split], "--report");
    const store = try std.fs.path.resolve(init.gpa, &.{try argValue(args[0..split], "--store")});
    defer init.gpa.free(store);
    const workspace = try std.fs.path.resolve(init.gpa, &.{try argValue(args[0..split], "--workspace")});
    defer init.gpa.free(workspace);
    const token = try std.fmt.allocPrint(init.gpa, "{x}", .{std.Io.Clock.awake.now(init.io).nanoseconds});
    defer init.gpa.free(token);
    const stage = try std.fmt.allocPrint(init.gpa, "{s}.session-stage-{s}", .{ store, token });
    defer init.gpa.free(stage);
    const lock = try std.fmt.allocPrint(init.gpa, "{s}.bstate-lock", .{store});
    defer init.gpa.free(lock);
    const journal_path = try std.fmt.allocPrint(init.gpa, "{s}.bstate-session.json", .{store});
    defer init.gpa.free(journal_path);
    try filesystem.validateLayout(store, workspace, stage);
    try std.Io.Dir.cwd().createDir(init.io, lock, .default_dir);
    defer std.Io.Dir.cwd().deleteDir(init.io, lock) catch {};
    try std.Io.Dir.cwd().createDir(init.io, stage, .default_dir);
    defer std.Io.Dir.cwd().deleteDir(init.io, stage) catch {};

    var rt = try runtime.Runtime.open(init.gpa, init.io, store);
    defer rt.close();
    const before_name = try std.fmt.allocPrint(init.gpa, "session-{s}-before", .{token});
    defer init.gpa.free(before_name);
    const after_name = try std.fmt.allocPrint(init.gpa, "session-{s}-after", .{token});
    defer init.gpa.free(after_name);

    try session_journal.publish(init.gpa, init.io, journal_path, .{
        .token = token, .store = store, .workspace = workspace,
        .before = before_name, .after = after_name, .phase = .started,
    });

    const before_start = std.Io.Clock.awake.now(init.io);
    _ = try checkpoint(init.gpa, init.io, &rt, before_name, workspace, stage, null);
    const before_end = std.Io.Clock.awake.now(init.io);
    try session_journal.publish(init.gpa, init.io, journal_path, .{
        .token = token, .store = store, .workspace = workspace,
        .before = before_name, .after = after_name, .phase = .before_captured,
    });

    var child = try std.process.spawn(init.io, .{
        .argv = args[split..],
        .cwd = .{ .path = workspace },
        .stdin = .inherit,
        .stdout = .inherit,
        .stderr = .inherit,
    });
    const term = try child.wait(init.io);
    const exit_code: i32 = switch (term) {
        .exited => |code| code,
        .signal => |signal| -@as(i32, @intCast(@intFromEnum(signal))),
        .stopped => |signal| -@as(i32, @intCast(@intFromEnum(signal))),
        .unknown => -1,
    };
    try session_journal.publish(init.gpa, init.io, journal_path, .{
        .token = token, .store = store, .workspace = workspace,
        .before = before_name, .after = after_name, .phase = .command_finished, .exit_code = exit_code,
    });
    const after_start = std.Io.Clock.awake.now(init.io);
    _ = try checkpoint(init.gpa, init.io, &rt, after_name, workspace, stage, before_name);
    const after_end = std.Io.Clock.awake.now(init.io);
    try session_journal.publish(init.gpa, init.io, journal_path, .{
        .token = token, .store = store, .workspace = workspace,
        .before = before_name, .after = after_name, .phase = .after_captured, .exit_code = exit_code,
    });

    const before = try loader.load(init.gpa, &rt, before_name);
    defer before.deinit();
    const after = try loader.load(init.gpa, &rt, after_name);
    defer after.deinit();
    const changes = try diffJson(init.gpa, before.value, after.value);
    defer init.gpa.free(changes);
    const report = try std.fmt.allocPrint(init.gpa,
        "{{\"before\":\"{s}\",\"after\":\"{s}\",\"exit_code\":{d},\"command_interrupted\":{},\"status\":\"{s}\",\"capture_before_seconds\":{d:.9},\"capture_after_seconds\":{d:.9},\"diff\":{s}}}\n",
        .{
            before_name,
            after_name,
            exit_code,
            exit_code < 0,
            if (exit_code == 0) "completed" else if (exit_code < 0) "command-interrupted" else "command-failed",
            durationSeconds(before_start, before_end),
            durationSeconds(after_start, after_end),
            changes,
        });
    defer init.gpa.free(report);
    if (report_path) |path| {
        var report_file = try std.Io.Dir.cwd().createFile(init.io, path, .{ .truncate = true });
        defer report_file.close(init.io);
        try report_file.writeStreamingAll(init.io, report);
    } else {
        try std.Io.File.stdout().writeStreamingAll(init.io, report);
    }
    try session_journal.publish(init.gpa, init.io, journal_path, .{
        .token = token, .store = store, .workspace = workspace,
        .before = before_name, .after = after_name, .phase = .completed, .exit_code = exit_code,
    });
    return @intCast(if (exit_code < 0) 128 else exit_code);
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const code = try run(init, args);
    if (code != 0) std.process.exit(code);
}
