const std = @import("std");

const Case = struct {
    name: []const u8,
    status: []const u8,
    exit_code: i32,
    seconds: f64,
};

fn code(term: std.process.Child.Term) i32 {
    return switch (term) {
        .exited => |value| value,
        .signal => |value| -@as(i32, @intCast(@intFromEnum(value))),
        .stopped => |value| -@as(i32, @intCast(@intFromEnum(value))),
        .unknown => -1,
    };
}

fn runCase(a: std.mem.Allocator, io: std.Io, cwd: []const u8, name: []const u8, argv: []const []const u8) !Case {
    const start = std.Io.Clock.awake.now(io);
    const result = try std.process.run(a, io, .{
        .argv = argv,
        .cwd = .{ .path = cwd },
        .stdout_limit = .limited(2 * 1024 * 1024),
        .stderr_limit = .limited(2 * 1024 * 1024),
    });
    defer a.free(result.stdout);
    defer a.free(result.stderr);
    const exit_code = code(result.term);
    const status = if (exit_code == 0) "PASS" else if (exit_code == 77) "BLOCKED" else "FAIL";
    const end = std.Io.Clock.awake.now(io);
    return .{
        .name = name,
        .status = status,
        .exit_code = exit_code,
        .seconds = @as(f64, @floatFromInt(start.durationTo(end).nanoseconds)) / 1_000_000_000.0,
    };
}

fn isOption(args: []const []const u8, name: []const u8) ?[]const u8 {
    for (args, 0..) |arg, i| if (std.mem.eql(u8, arg, name) and i + 1 < args.len) return args[i + 1];
    return null;
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const root = try std.process.currentPathAlloc(init.io, init.gpa);
    defer init.gpa.free(root);
    const bstate = try std.fs.path.join(init.gpa, &.{ root, "bstate" });
    defer init.gpa.free(bstate);
    var cases: std.ArrayList(Case) = .empty;
    defer cases.deinit(init.gpa);

    const commands = [_]struct { cwd: []const u8, name: []const u8, argv: []const []const u8 }{
        .{ .cwd = root, .name = "architecture", .argv = &.{ "zig", "build", "architecture" } },
        .{ .cwd = root, .name = "core_build", .argv = &.{ "zig", "build" } },
        .{ .cwd = root, .name = "core_unit_tests", .argv = &.{ "zig", "build", "test" } },
        .{ .cwd = root, .name = "core_zstd_build", .argv = &.{ "zig", "build", "-Dzstd=true" } },
        .{ .cwd = root, .name = "core_zstd_tests", .argv = &.{ "zig", "build", "test", "-Dzstd=true" } },
        .{ .cwd = bstate, .name = "bstate_build", .argv = &.{ "zig", "build" } },
        .{ .cwd = bstate, .name = "bstate_unit_tests", .argv = &.{ "zig", "build", "test" } },
        .{ .cwd = bstate, .name = "bstate_benchmark_smoke", .argv = &.{ "./zig-out/bin/bstate-benchmark", "--files", "8", "--bytes", "256", "--rounds", "3" } },
        .{ .cwd = bstate, .name = "bstate_longrun_smoke", .argv = &.{ "./zig-out/bin/bstate-longrun", "--checkpoints", "100", "--files", "8", "--bytes", "256", "--rollback-every", "25" } },
    };
    for (commands) |command| try cases.append(init.gpa, try runCase(init.gpa, init.io, command.cwd, command.name, command.argv));

    var passed: usize = 0;
    var failed: usize = 0;
    var blocked: usize = 0;
    for (cases.items) |item| {
        if (std.mem.eql(u8, item.status, "PASS")) passed += 1
        else if (std.mem.eql(u8, item.status, "BLOCKED")) blocked += 1
        else failed += 1;
    }
    const report = try std.json.Stringify.valueAlloc(init.gpa, .{
        .status = if (failed != 0) "FAIL" else if (blocked != 0) "PARTIAL" else "PASS",
        .runner = "kokob-verify",
        .toolchain = "zig",
        .passed = passed,
        .failed = failed,
        .blocked = blocked,
        .cases = cases.items,
        .linux_crash_matrix = .{ .status = "not-run", .reason = "manual workflow only" },
    }, .{});
    defer init.gpa.free(report);
    if (isOption(args, "--output")) |path| {
        const file = try std.Io.Dir.cwd().createFile(init.io, path, .{ .truncate = true });
        defer file.close(init.io);
        try file.writeStreamingAll(init.io, report);
        try file.writeStreamingAll(init.io, "\n");
    }
    try std.Io.File.stdout().writeStreamingAll(init.io, report);
    try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
    if (failed != 0) std.process.exit(1);
}
