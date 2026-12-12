const std = @import("std");
const core = @import("../engine.zig");
const Engine = core.Engine;
fn eq(x: []const u8, y: []const u8) bool { return std.mem.eql(u8, x, y); }
fn json(init: std.process.Init, value: anytype) !void {
    const bytes = try std.json.Stringify.valueAlloc(init.gpa, value, .{});
    defer init.gpa.free(bytes);
    try std.Io.File.stdout().writeStreamingAll(init.io, bytes);
    try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
}
fn number(comptime T: type, value: []const u8) !T {
    return std.fmt.parseInt(T, value, 10) catch error.InvalidArguments;
}
pub fn run(init: std.process.Init, args: anytype) !void {
    if (args.len < 4) return error.InvalidArguments;
    const a = init.gpa; const root = args[2]; const command = args[3];
    if (eq(command, "ingest")) {
        // Each group is a separate durable transaction; if a later group
        // fails, the committed prefix is intentionally retained.
        if (args.len < 10 or (args.len-8)%2 != 0) return error.InvalidArguments;
        const interval = try number(u64, args[4]);
        const batch_size = try number(usize, args[5]);
        if (batch_size == 0 or batch_size > 4096) return error.InvalidArguments;
        const is_packed = if (eq(args[6], "packed")) true else if (eq(args[6], "loose")) false else return error.InvalidArguments;
        const reuse = if (eq(args[7], "1")) true else if (eq(args[7], "0")) false else return error.InvalidArguments;
        const n = (args.len-8)/2;
        if (n > 65536) return error.InvalidArguments;
        const files = try a.alloc(core.BatchFile, n); defer a.free(files);
        for (files, 0..) |*entry, i| entry.* = .{ .key = args[8+2*i], .path = args[9+2*i] };
        var engine = try Engine.openWithOptions(a, init.io, root, .{ .checkpoint_every_transactions = interval, .reuse_wal_handle = reuse });
        defer engine.deinit();
        var offset: usize = 0;
        while (offset < n) {
            const end = @min(n, offset+batch_size);
            try engine.putFiles(files[offset..end], is_packed);
            offset = end;
        }
        try json(init, .{ .files = n, .batch_size = batch_size, .checkpoint_interval = interval,
            .checkpoint_due = engine.checkpointDue(), .runtime = engine.stats, .wal_io = engine.walIoStats() });
    } else if (eq(command, "read")) {
        if (args.len != 10) return error.InvalidArguments;
        const mib = try number(usize, args[4]);
        if (mib > 64) return error.CacheBudgetTooLarge;
        const start = try number(u64, args[6]);
        const len = try number(usize, args[7]);
        const repeats = try number(usize, args[8]);
        if (len > 16*1024*1024 or repeats == 0 or repeats > 100000) return error.InvalidArguments;
        const integrity: Engine.RangeIntegrity = if (eq(args[9], "full")) .full_blob else if (eq(args[9], "chunks")) .touched_chunks else return error.InvalidArguments;
        var engine = try Engine.openReadOnlyWithOptions(a, init.io, root, .{ .read_cache_bytes = mib*1024*1024 }); defer engine.deinit();
        var result: [32]u8 = undefined;
        for (0..repeats) |i| {
            const bytes = try engine.readKeyRange(args[5], start, len, integrity); defer a.free(bytes);
            var actual: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(bytes, &actual, .{});
            if (i == 0) result = actual else if (!std.mem.eql(u8, &result, &actual)) return error.ContentIntegrityFailed;
        }
        try json(init, .{ .repeats = repeats, .range_bytes = len, .integrity = @tagName(integrity),
            .sha256 = std.fmt.bytesToHex(result, .lower), .cache = engine.cacheStats(), .wal_io=engine.walIoStats() });
    } else if (eq(command, "replay")) {
        if(args.len!=4)return error.InvalidArguments;
        var engine=try Engine.openReadOnly(a,init.io,root);defer engine.deinit();
        try json(init,.{.version_namespaces=engine.versions.namespaces.count(),.version_events=engine.versions.events.items.len,.committed_transactions=engine.log.committed_transactions,.wal_io=engine.walIoStats()});
    } else if (eq(command, "version-checkpoint-create")) {
        if (args.len != 5 or !eq(args[4], "--apply")) return error.InvalidArguments;
        if (!Engine.directorySyncSupported()) return error.DirectorySyncUnsupported;
        var engine = try Engine.open(a, init.io, root); defer engine.deinit();
        const report = try engine.createVersionCheckpoint();
        try json(init, report);
        if (report.status != .matched) return error.VersionCheckpointMismatch;
    } else if (eq(command, "version-checkpoint-inspect")) {
        if (args.len != 4) return error.InvalidArguments;
        var engine = try Engine.openReadOnly(a, init.io, root); defer engine.deinit();
        const report = try engine.inspectVersionCheckpoint();
        try json(init, report);
        if (report.status != .matched) return error.VersionCheckpointUnavailable;
    } else if (eq(command, "checkpoint")) {
        if (args.len != 4) return error.InvalidArguments;
        var engine = try Engine.open(a, init.io, root); defer engine.deinit();
        try engine.checkpointNow();
        try json(init, .{ .runtime = engine.stats });
    } else return error.InvalidArguments;
}
