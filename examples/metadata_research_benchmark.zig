const std = @import("std");
const reclaim = @import("metadata_reclamation");
const incremental = @import("incremental_metadata");

const Result = struct {
    objects: usize,
    batch_size: usize,
    batches: usize,
    baseline_clone_entries: usize,
    baseline_clone_entry_bytes: usize,
    baseline_seconds: f64,
    reclamation_seconds: f64,
    reclamation_peak_nodes: usize,
    reclamation_peak_node_bytes: usize,
    reclamation_final_nodes: usize,
    incremental_seconds: f64,
    incremental_peak_nodes: usize,
    incremental_peak_node_bytes: usize,
    incremental_final_nodes: usize,
    all_reconstructed: bool,
    incremental_all_reconstructed: bool,
};

fn number(value: []const u8) !usize {
    return std.fmt.parseInt(usize, value, 10) catch error.InvalidArguments;
}

fn elapsedSeconds(start: i128, end: i128) f64 {
    return @as(f64, @floatFromInt(end - start)) / 1_000_000_000.0;
}

fn makeKey(value: usize) reclaim.Key {
    var result: reclaim.Key = @splat(0);
    std.mem.writeInt(u64, result[8..16], @intCast(value), .big);
    return result;
}

fn writeJson(init: std.process.Init, result: Result) !void {
    const bytes = try std.json.Stringify.valueAlloc(init.gpa, result, .{});
    defer init.gpa.free(bytes);
    try std.Io.File.stdout().writeStreamingAll(init.io, bytes);
    try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 3) return error.InvalidArguments;
    const objects = try number(args[1]);
    const batch_size = try number(args[2]);
    if (objects == 0 or batch_size == 0 or batch_size > reclaim.max_updates) return error.InvalidArguments;

    var baseline = std.AutoHashMap(usize, u64).init(init.gpa);
    defer baseline.deinit();
    var baseline_clone_entries: usize = 0;
    var baseline_clone_entry_bytes: usize = 0;
    const baseline_start: i128 = @intCast(std.Io.Clock.Timestamp.now(init.io, .awake).raw.nanoseconds);
    var offset: usize = 0;
    while (offset < objects) {
        const count = @min(batch_size, objects - offset);
        var next = std.AutoHashMap(usize, u64).init(init.gpa);
        errdefer next.deinit();
        try next.ensureTotalCapacity(@intCast(baseline.count() + count));
        var iterator = baseline.iterator();
        while (iterator.next()) |entry| {
            try next.put(entry.key_ptr.*, entry.value_ptr.*);
        }
        baseline_clone_entries += baseline.count();
        baseline_clone_entry_bytes += baseline.count() * (@sizeOf(usize) + @sizeOf(u64));
        for (0..count) |index| try next.put(offset + index, @intCast(offset + index));
        baseline.deinit();
        baseline = next;
        offset += count;
    }
    const baseline_seconds = elapsedSeconds(baseline_start, @intCast(std.Io.Clock.Timestamp.now(init.io, .awake).raw.nanoseconds));

    var engine = reclaim.Engine.init(init.gpa);
    defer engine.deinit();
    var root = try engine.empty();
    const reclamation_start: i128 = @intCast(std.Io.Clock.Timestamp.now(init.io, .awake).raw.nanoseconds);
    offset = 0;
    var reconstructed = true;
    while (offset < objects) {
        const count = @min(batch_size, objects - offset);
        const updates = try init.gpa.alloc(reclaim.Entry, count);
        defer init.gpa.free(updates);
        for (0..count) |index| updates[index] = .{ .key = makeKey(offset + index), .value = @intCast(offset + index) };
        const next = try engine.apply(root, updates);
        engine.release(root);
        root = next;
        offset += count;
    }
    for (0..objects) |index| {
        if (reclaim.Engine.get(root, makeKey(index)) != @as(?u64, @intCast(index))) {
            reconstructed = false;
            break;
        }
    }
    const reclamation_seconds = elapsedSeconds(reclamation_start, @intCast(std.Io.Clock.Timestamp.now(init.io, .awake).raw.nanoseconds));
    const peak_nodes = engine.peakNodeCount();
    const final_nodes = engine.nodeCount();
    engine.release(root);

    var incremental_engine = incremental.Engine.init(init.gpa);
    defer incremental_engine.deinit();
    var incremental_root = try incremental_engine.empty();
    const incremental_start: i128 = @intCast(std.Io.Clock.Timestamp.now(init.io, .awake).raw.nanoseconds);
    offset = 0;
    while (offset < objects) {
        const count = @min(batch_size, objects - offset);
        const updates = try init.gpa.alloc(incremental.Entry, count);
        defer init.gpa.free(updates);
        for (0..count) |index| updates[index] = .{ .key = @intCast(offset + index), .value = @intCast(offset + index) };
        const next = try incremental_engine.apply(incremental_root, updates);
        incremental_engine.release(incremental_root);
        incremental_root = next;
        offset += count;
    }
    var incremental_reconstructed = true;
    for (0..objects) |index| {
        if (incremental.Engine.get(incremental_root, @intCast(index)) == null or
            incremental.Engine.get(incremental_root, @intCast(index)).?.value != @as(u64, @intCast(index)))
        {
            incremental_reconstructed = false;
            break;
        }
    }
    const incremental_seconds = elapsedSeconds(incremental_start, @intCast(std.Io.Clock.Timestamp.now(init.io, .awake).raw.nanoseconds));
    const incremental_peak_nodes = incremental_engine.peakNodeCount();
    const incremental_final_nodes = incremental_engine.nodeCount();
    incremental_engine.release(incremental_root);

    try writeJson(init, .{
        .objects = objects,
        .batch_size = batch_size,
        .batches = (objects + batch_size - 1) / batch_size,
        .baseline_clone_entries = baseline_clone_entries,
        .baseline_clone_entry_bytes = baseline_clone_entry_bytes,
        .baseline_seconds = baseline_seconds,
        .reclamation_seconds = reclamation_seconds,
        .reclamation_peak_nodes = peak_nodes,
        .reclamation_peak_node_bytes = peak_nodes * reclaim.node_size,
        .reclamation_final_nodes = final_nodes,
        .incremental_seconds = incremental_seconds,
        .incremental_peak_nodes = incremental_peak_nodes,
        .incremental_peak_node_bytes = incremental_peak_nodes * reclaim.node_size,
        .incremental_final_nodes = incremental_final_nodes,
        .all_reconstructed = reconstructed,
        .incremental_all_reconstructed = incremental_reconstructed,
    });
}
