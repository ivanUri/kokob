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

fn defaultRoot(a: std.mem.Allocator, init: std.process.Init, prefix: []const u8) ![]u8 {
    const key = if (comptime @import("builtin").os.tag == .windows) "TEMP" else "TMPDIR";
    const base = init.minimal.environ.getAlloc(init.gpa, key) catch try init.gpa.dupe(u8, ".zig-cache/tmp");
    defer init.gpa.free(base);
    const name = try std.fmt.allocPrint(a, "{s}-{x}", .{ prefix, std.Io.Clock.awake.now(init.io).nanoseconds });
    defer a.free(name);
    return std.fs.path.join(a, &.{ base, name });
}

fn lastMutation(checkpoint: usize, file_index: usize, files: usize) usize {
    if (checkpoint <= file_index) return 0;
    return file_index + 1 + (checkpoint - (file_index + 1)) / files * files;
}

fn lessF64(_: void, lhs: f64, rhs: f64) bool {
    return lhs < rhs;
}

fn percentile(values: []const f64, rank: usize) f64 {
    if (values.len == 0) return 0;
    const index = @min(values.len - 1, (values.len * rank + 99) / 100 - 1);
    return values[index];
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
    base: ?manifest.Manifest,
) !void {
    _ = try filesystem.captureQuiescentWithBase(a, io, rt, name, workspace, stage, base);
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const checkpoints = try number(args, "--checkpoints", 1000);
    const files = try number(args, "--files", 8);
    const bytes = try number(args, "--bytes", 1024);
    const rollback_every = try number(args, "--rollback-every", 100);
    // The current Core version journal is bounded at 32 MiB / 65,536 events.
    // BState publishes multiple version events per checkpoint, so fail early
    // before a long run reaches the Core envelope and reports VersionJournalLimit.
    if (checkpoints == 0 or checkpoints > 20000 or files == 0 or files > 128 or bytes == 0 or bytes > 1024 * 1024 or rollback_every == 0 or rollback_every > checkpoints) return error.InvalidArguments;

    const root = if (std.mem.eql(u8, option(args, "--root", ""), ""))
        try defaultRoot(init.gpa, init, "kokob-bstate-longrun")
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
    var total_samples: std.ArrayList(f64) = .empty;
    defer total_samples.deinit(init.gpa);
    var write_samples: std.ArrayList(f64) = .empty;
    defer write_samples.deinit(init.gpa);
    var load_samples: std.ArrayList(f64) = .empty;
    defer load_samples.deinit(init.gpa);
    var capture_samples: std.ArrayList(f64) = .empty;
    defer capture_samples.deinit(init.gpa);
    var rollback_samples: std.ArrayList(f64) = .empty;
    defer rollback_samples.deinit(init.gpa);
    const sample_stride = if (checkpoints < 100) 1 else checkpoints / 100;
    var interval_samples: std.ArrayList(struct {
        checkpoint: usize,
        total_seconds: f64,
        write_seconds: f64,
        load_seconds: f64,
        capture_seconds: f64,
    }) = .empty;
    defer interval_samples.deinit(init.gpa);
    const start = std.Io.Clock.awake.now(init.io);

    for (1..checkpoints + 1) |checkpoint| {
        const file_index = (checkpoint - 1) % files;
        const checkpoint_start = std.Io.Clock.awake.now(init.io);
        const write_start = std.Io.Clock.awake.now(init.io);
        fill(data, checkpoint, file_index);
        const path = try std.fmt.allocPrint(init.gpa, "{s}/{d}", .{ workspace, file_index });
        defer init.gpa.free(path);
        try writeFile(init.io, path, data);
        const write_end = std.Io.Clock.awake.now(init.io);

        const name = try std.fmt.allocPrint(init.gpa, "checkpoint-{d}", .{checkpoint});
        defer init.gpa.free(name);
        var base_parsed: ?std.json.Parsed(manifest.Manifest) = null;
        if (previous) |old| base_parsed = try loader.load(init.gpa, &rt, old);
        const load_end = std.Io.Clock.awake.now(init.io);
        const capture_start = load_end;
        try capture(init.gpa, init.io, &rt, name, workspace, stage, if (base_parsed) |value| value.value else null);
        const capture_end = std.Io.Clock.awake.now(init.io);
        if (base_parsed) |value| value.deinit();
        if (previous) |old| init.gpa.free(old);
        previous = try init.gpa.dupe(u8, name);

        const total_seconds = @as(f64, @floatFromInt(checkpoint_start.durationTo(capture_end).nanoseconds)) / 1_000_000_000.0;
        const write_seconds = @as(f64, @floatFromInt(write_start.durationTo(write_end).nanoseconds)) / 1_000_000_000.0;
        const load_seconds = @as(f64, @floatFromInt(checkpoint_start.durationTo(load_end).nanoseconds)) / 1_000_000_000.0 - write_seconds;
        const capture_seconds = @as(f64, @floatFromInt(capture_start.durationTo(capture_end).nanoseconds)) / 1_000_000_000.0;
        try total_samples.append(init.gpa, total_seconds);
        try write_samples.append(init.gpa, write_seconds);
        try load_samples.append(init.gpa, load_seconds);
        try capture_samples.append(init.gpa, capture_seconds);
        if (checkpoint == 1 or checkpoint % sample_stride == 0 or checkpoint == checkpoints) {
            try interval_samples.append(init.gpa, .{ .checkpoint = checkpoint, .total_seconds = total_seconds, .write_seconds = write_seconds, .load_seconds = load_seconds, .capture_seconds = capture_seconds });
        }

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
            const rollback_elapsed = @as(f64, @floatFromInt(rollback_start.durationTo(rollback_end).nanoseconds)) / 1_000_000_000.0;
            rollback_seconds += rollback_elapsed;
            try rollback_samples.append(init.gpa, rollback_elapsed);
            verified_rollbacks += 1;
        }
    }

    const end = std.Io.Clock.awake.now(init.io);
    std.mem.sort(f64, total_samples.items, {}, lessF64);
    std.mem.sort(f64, write_samples.items, {}, lessF64);
    std.mem.sort(f64, load_samples.items, {}, lessF64);
    std.mem.sort(f64, capture_samples.items, {}, lessF64);
    std.mem.sort(f64, rollback_samples.items, {}, lessF64);
    const report = try std.json.Stringify.valueAlloc(init.gpa, .{
        .workload = .{ .checkpoints = checkpoints, .files = files, .bytes = bytes, .rollback_every = rollback_every, .root = root },
        .verified_rollbacks = verified_rollbacks,
        .all_reconstructed = true,
        .elapsed_seconds = @as(f64, @floatFromInt(start.durationTo(end).nanoseconds)) / 1_000_000_000.0,
        .rollback_seconds = rollback_seconds,
        .latency_samples = total_samples.items.len,
        .sample_stride = sample_stride,
        .latency = .{
            .total = .{ .p50 = percentile(total_samples.items, 50), .p95 = percentile(total_samples.items, 95), .p99 = percentile(total_samples.items, 99), .max = total_samples.items[total_samples.items.len - 1] },
            .write = .{ .p50 = percentile(write_samples.items, 50), .p95 = percentile(write_samples.items, 95), .p99 = percentile(write_samples.items, 99), .max = write_samples.items[write_samples.items.len - 1] },
            .load_manifest = .{ .p50 = percentile(load_samples.items, 50), .p95 = percentile(load_samples.items, 95), .p99 = percentile(load_samples.items, 99), .max = load_samples.items[load_samples.items.len - 1] },
            .capture_publish = .{ .p50 = percentile(capture_samples.items, 50), .p95 = percentile(capture_samples.items, 95), .p99 = percentile(capture_samples.items, 99), .max = capture_samples.items[capture_samples.items.len - 1] },
            .rollback = .{ .p50 = percentile(rollback_samples.items, 50), .p95 = percentile(rollback_samples.items, 95), .p99 = percentile(rollback_samples.items, 99), .max = if (rollback_samples.items.len == 0) 0 else rollback_samples.items[rollback_samples.items.len - 1] },
        },
        .interval_samples = interval_samples.items,
    }, .{});
    defer init.gpa.free(report);
    try std.Io.File.stdout().writeStreamingAll(init.io, report);
    try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
}
