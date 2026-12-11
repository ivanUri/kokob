const std = @import("std");
const engine_mod = @import("engine.zig");
const Engine = engine_mod.Engine;
const objects = @import("storage/object_store.zig");
const build_options = @import("build_options");

fn usage() void {
    std.debug.print(
        \\KokoB v0.2 - embedded versioned storage
        \\
        \\Usage:
        \\  kokob init [store]
        \\  kokob put <key> <file> [store]
        \\  kokob snapshot <name> [store]
        \\  kokob list [store]
        \\  kokob get <key> <output-file> [store]
        \\  kokob restore <snapshot> [store]
        \\  kokob verify [store]
        \\
        \\Default store: .kokob
        \\
    , .{});
}

pub fn main(init: std.process.Init) void {
    run(init) catch |err| {
        std.debug.print("kokob: {s}\n", .{@errorName(err)});
        usage();
        std.process.exit(1);
    };
}

fn run(init: std.process.Init) !void {
    const allocator = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) {
        usage();
        return;
    }

    const command = args[1];
    const root: []const u8 = if (std.mem.eql(u8, command, "init") or std.mem.eql(u8, command, "list") or std.mem.eql(u8, command, "verify"))
        (if (args.len > 2) args[2] else ".kokob")
    else if (std.mem.eql(u8, command, "put"))
        (if (args.len > 4) args[4] else ".kokob")
    else if (std.mem.eql(u8, command, "snapshot") or std.mem.eql(u8, command, "restore"))
        (if (args.len > 3) args[3] else ".kokob")
    else if (std.mem.eql(u8, command, "get"))
        (if (args.len > 4) args[4] else ".kokob")
    else if (std.mem.eql(u8, command, "crash-batch"))
        (if (args.len > 6) args[6] else ".kokob")
    else
        ".kokob";

    if (comptime build_options.crash_hooks) {
        if (std.mem.eql(u8, command, "crash-batch")) {
            if (args.len != 7) return error.InvalidArguments;
            var batch_engine = try Engine.open(allocator, init.io, root);
            defer batch_engine.deinit();
            const first = try objects.putFile(allocator, init.io, root, args[3]);
            const second = try objects.putFile(allocator, init.io, root, args[5]);
            const mutations = [_]engine_mod.Mutation{
                .{ .put_reference = .{ .key = args[2], .digest = first.digest } },
                .{ .put_reference = .{ .key = args[4], .digest = second.digest } },
            };
            try batch_engine.transact(&mutations);
            return;
        }
    }

    const read_only = std.mem.eql(u8, command, "verify") or std.mem.eql(u8, command, "list") or std.mem.eql(u8, command, "get");
    var engine = if (read_only) try Engine.openReadOnly(allocator, init.io, root) else try Engine.open(allocator, init.io, root);
    defer engine.deinit();
    if (!Engine.directorySyncSupported()) {
        std.debug.print("warning: this platform does not provide KokoB directory metadata sync; file contents are synced, but create/rename power-loss durability is not guaranteed\n", .{});
    }

    if (std.mem.eql(u8, command, "init")) {
        std.debug.print("initialized KokoB store at {s}\n", .{root});
    } else if (std.mem.eql(u8, command, "put")) {
        if (args.len < 4) return error.InvalidArguments;
        try engine.putFile(args[2], args[3]);
    } else if (std.mem.eql(u8, command, "snapshot")) {
        if (args.len < 3) return error.InvalidArguments;
        try engine.snapshot(args[2]);
        std.debug.print("snapshot created: {s}\n", .{args[2]});
    } else if (std.mem.eql(u8, command, "list")) {
        try engine.listSnapshots();
    } else if (std.mem.eql(u8, command, "get")) {
        if (args.len < 4) return error.InvalidArguments;
        try engine.getFile(args[2], args[3]);
    } else if (std.mem.eql(u8, command, "restore")) {
        if (args.len < 3) return error.InvalidArguments;
        try engine.restore(args[2]);
        std.debug.print("working state restored from snapshot: {s}\n", .{args[2]});
    } else if (std.mem.eql(u8, command, "verify")) {
        const report = try engine.verifyInventory();
        std.debug.print("verified references={d} reachable={d} physical={d} orphan={d} temporary={d} missing={d} corrupt={d} unexpected={d} diagnostics={d}{s}\n", .{ report.current_references, report.unique_reachable, report.physical_objects, report.orphan_objects, report.stale_temporary, report.missing_objects, report.corrupt_objects, report.unexpected_entries, report.diagnostic_count, if (report.diagnostics_truncated) " (truncated)" else "" });
        for (report.diagnostics[0..report.diagnostic_count]) |diagnostic| {
            std.debug.print("integrity {s}: {s}\n", .{ @tagName(diagnostic.kind), diagnostic.path[0..@as(usize, diagnostic.path_len)] });
        }
        if (report.missing_objects != 0 or report.corrupt_objects != 0 or report.unexpected_entries != 0) return error.IntegrityCheckFailed;
    } else {
        usage();
        return;
    }
}

test {
    _ = @import("core/hash.zig");
    _ = @import("core/key.zig");
    _ = @import("core/ids.zig");
    _ = @import("core/format.zig");
    _ = @import("storage/manifest.zig");
    _ = @import("storage/catalog.zig");
    _ = @import("storage/chunker.zig");
    _ = @import("storage/blob_manifest.zig");
    _ = @import("storage/pack.zig");
    _ = @import("storage/content_index.zig");
    _ = @import("storage/chunk_store.zig");
    _ = @import("storage/content_store.zig");
    _ = @import("storage/snapshot_registry.zig");
    _ = @import("storage/segment.zig");
    _ = @import("storage/transaction.zig");
    _ = @import("storage/recovery.zig");
    _ = @import("storage/checkpoint.zig");
    _ = @import("storage/checkpoint_image.zig");
    _ = @import("storage/durability.zig");
    _ = @import("storage/fault_simulator.zig");
    _ = @import("storage/backend.zig");
    _ = @import("storage/log_store.zig");
    _ = @import("engine.zig");
}
