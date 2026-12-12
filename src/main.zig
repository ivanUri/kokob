const std = @import("std");
const engine_mod = @import("engine.zig");
const Engine = engine_mod.Engine;
const objects = @import("storage/object_store.zig");
const build_options = @import("build_options");

const JsonDiagnostic = struct { kind: []const u8, path: []const u8 };

fn verifyJsonAlloc(allocator: std.mem.Allocator, report: Engine.IntegrityReport) ![]u8 {
    const diagnostics = try allocator.alloc(JsonDiagnostic, report.diagnostic_count);
    defer allocator.free(diagnostics);
    for (report.diagnostics[0..report.diagnostic_count], 0..) |diagnostic, index| {
        diagnostics[index] = .{
            .kind = @tagName(diagnostic.kind),
            .path = diagnostic.path[0..@as(usize, diagnostic.path_len)],
        };
    }
    const status = if (report.missing_objects != 0 or report.corrupt_objects != 0 or report.unexpected_entries != 0)
        "corrupt"
    else if (report.recovery_required)
        "recovery_required"
    else if (report.invalid_checkpoint_slots != 0 or report.checkpoint_image_fallback or report.stale_temporary != 0 or !report.directory_sync_supported)
        "degraded"
    else
        "healthy";
    return std.json.Stringify.valueAlloc(allocator, .{
        .status = status,
        .zstd_version = @import("storage/compression.zig").version(),
        .current_references = report.current_references,
        .version_namespaces = report.version_namespaces,
        .version_objects = report.version_objects,
        .version_revisions = report.version_revisions,
        .version_snapshots = report.version_snapshots,
        .version_tags = report.version_tags,
        .pinned_blobs = report.pinned_blobs,
        .unique_reachable = report.unique_reachable,
        .physical_objects = report.physical_objects,
        .packed_objects = report.packed_objects,
        .pack_count = report.pack_count,
        .unique_chunks = report.unique_chunks,
        .chunk_references = report.chunk_references,
        .packed_logical_bytes = report.packed_logical_bytes,
        .unique_chunk_bytes = report.unique_chunk_bytes,
        .stored_chunk_bytes = report.stored_chunk_bytes,
        .pack_bytes = report.pack_bytes,
        .manifest_bytes = report.manifest_bytes,
        .physical_chunk_records = report.physical_chunk_records,
        .physical_stored_bytes = report.physical_stored_bytes,
        .referenced_unique_chunks = report.referenced_unique_chunks,
        .referenced_unique_bytes = report.referenced_unique_bytes,
        .referenced_stored_bytes = report.referenced_stored_bytes,
        .reused_chunk_references = report.chunk_references -| report.referenced_unique_chunks,
        .pack_metadata_bytes = report.pack_bytes -| report.physical_stored_bytes,
        .pack_utilization = if (report.pack_count == 0) null else @as(?f64, @as(f64, @floatFromInt(report.pack_bytes)) / @as(f64, @floatFromInt(report.pack_count * @import("storage/chunk_store.zig").max_pack_bytes))),
        .dedup_ratio = if (report.referenced_unique_bytes == 0 or report.corrupt_objects != 0 or report.missing_objects != 0) null else @as(?f64, @as(f64, @floatFromInt(report.packed_logical_bytes)) / @as(f64, @floatFromInt(report.referenced_unique_bytes))),
        .compression_ratio = if (report.referenced_stored_bytes == 0 or report.corrupt_objects != 0 or report.missing_objects != 0) null else @as(?f64, @as(f64, @floatFromInt(report.referenced_unique_bytes)) / @as(f64, @floatFromInt(report.referenced_stored_bytes))),
        .orphan_objects = report.orphan_objects,
        .stale_temporary = report.stale_temporary,
        .missing_objects = report.missing_objects,
        .corrupt_objects = report.corrupt_objects,
        .unexpected_entries = report.unexpected_entries,
        .recovery_required = report.recovery_required,
        .incomplete_transactions = report.incomplete_transactions,
        .invalid_checkpoint_slots = report.invalid_checkpoint_slots,
        .checkpoint_image_fallback = report.checkpoint_image_fallback,
        .directory_sync_supported = report.directory_sync_supported,
        .diagnostics_truncated = report.diagnostics_truncated,
        .diagnostics = diagnostics,
    }, .{});
}

fn isRecoveryError(err: anyerror) bool {
    return err == error.RecoveryRequired or err == error.StoreNeedsRecovery or err == error.IncompleteTransaction;
}

fn isDegradedError(err: anyerror) bool {
    return err == error.Degraded;
}

fn isCorruptionError(err: anyerror) bool {
    return err == error.IntegrityCheckFailed or err == error.CorruptSegment or err == error.MissingSegment or
        err == error.SegmentSequenceGap or err == error.InvalidFooter or err == error.InvalidFrame or
        err == error.CatalogReplayMismatch or err == error.SnapshotReplayMismatch or
        err == error.VersionReplayMismatch or err == error.InvalidVersionJournal or
        err == error.InvalidSegmentDirectory or err == error.SymLinkLoop or err == error.NotDir or
        (err != error.FileNotFound and Engine.isContentCorruption(err));
}

fn isVerifyJsonArgs(init: std.process.Init) bool {
    const args = init.minimal.args.toSlice(init.arena.allocator()) catch return false;
    return args.len > 2 and std.mem.eql(u8, args[1], "verify") and std.mem.eql(u8, args[2], "--json");
}

fn usage() void {
    std.debug.print(
        \\KokoB v0.2 - embedded versioned storage
        \\
        \\Usage:
        \\  kokob init [store]
        \\  kokob put <key> <file> [store]
        \\  kokob put-chunked <key> <file> [store]
        \\  kokob put-fixed <key> <file> [store]
        \\  kokob put-zstd <key> <file> [store]
        \\  kokob snapshot <name> [store]
        \\  kokob list [store]
        \\  kokob get <key> <output-file> [store]
        \\  kokob restore <snapshot> [store]
        \\  kokob verify [store]
        \\  kokob verify --json [store]
        \\  kokob perf <store> ingest <checkpoint-every> <batch-size> <loose|packed> <reuse-wal:0|1> <key> <file> ...
        \\  kokob perf <store> read <cache-MiB> <key> <offset> <length> <repeats> <full|chunks>
        \\  kokob format capabilities | inspect <file> | bundle <directory>
        \\  kokob perf <store> replay
        \\  kokob perf <store> checkpoint
        \\  kokob perf <store> version-checkpoint-create --apply
        \\  kokob perf <store> version-checkpoint-inspect
        \\  kokob maintenance <store> <command> [arguments...]
        \\  kokob version <store> <command> [arguments...]
        \\  version commands: namespace, namespaces, put, put-loose, delete, objects,
        \\    history, head, revision, get, get-revision, restore-revision, snapshot,
        \\    snapshot-set, snapshots, snapshot-info, restore, tag, untag, tags, diff, diff-snapshots,
        \\    export, import
        \\
        \\Default store: .kokob
        \\
    , .{});
}

pub fn main(init: std.process.Init) void {
    run(init) catch |err| {
        const json_mode = isVerifyJsonArgs(init);
        if (json_mode and err != error.IntegrityCheckFailed and err != error.RecoveryRequired and err != error.Degraded) {
            const status = if (isCorruptionError(err)) "corrupt" else if (isRecoveryError(err)) "recovery_required" else "operational_error";
            const json = std.json.Stringify.valueAlloc(init.gpa, .{ .status = status, .error_name = @errorName(err) }, .{}) catch {
                std.process.exit(1);
            };
            defer init.gpa.free(json);
            std.Io.File.stdout().writeStreamingAll(init.io, json) catch {};
            std.Io.File.stdout().writeStreamingAll(init.io, "\n") catch {};
        } else if (!json_mode) {
            std.debug.print("kokob: {s}\n", .{@errorName(err)});
            if (err != error.IntegrityCheckFailed and err != error.RecoveryRequired and err != error.Degraded) usage();
        }
        const exit_code: u8 = if (isCorruptionError(err) or err == error.IntegrityCheckFailed) 3 else if (isRecoveryError(err)) 2 else if (isDegradedError(err)) 4 else 1;
        std.process.exit(exit_code);
    };
}

fn isPackedPut(command: []const u8) bool {
    return std.mem.eql(u8, command, "put-chunked") or std.mem.eql(u8, command, "put-fixed") or std.mem.eql(u8, command, "put-zstd");
}

fn run(init: std.process.Init) !void {
    const allocator = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) {
        usage();
        return;
    }

    const command = args[1];
    if (std.mem.eql(u8, command, "format")) return @import("cli/format.zig").run(init,args);
    if (std.mem.eql(u8, command, "perf")) return @import("cli/performance.zig").run(init, args);
    if (std.mem.eql(u8, command, "maintenance")) return @import("cli/maintenance.zig").run(init, args);
    if (std.mem.eql(u8, command, "version")) return @import("cli/version.zig").run(init, args);
    const verify_json = std.mem.eql(u8, command, "verify") and args.len > 2 and std.mem.eql(u8, args[2], "--json");
    const root: []const u8 = if (verify_json)
        (if (args.len > 3) args[3] else ".kokob")
    else if (std.mem.eql(u8, command, "init") or std.mem.eql(u8, command, "list") or std.mem.eql(u8, command, "verify"))
        (if (args.len > 2) args[2] else ".kokob")
    else if (std.mem.eql(u8, command, "put") or isPackedPut(command))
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
    } else if (isPackedPut(command)) {
        if (args.len < 4) return error.InvalidArguments;
        const config: @import("storage/chunker.zig").Config = .{ .algorithm = if (std.mem.eql(u8, command, "put-fixed")) .fixed_v1 else .gear_v1 };
        const policy: ?@import("storage/compression.zig").Policy = if (std.mem.eql(u8, command, "put-zstd")) .{} else null;
        if (policy != null and !build_options.zstd) return error.UnsupportedCodec;
        try engine.putChunkedFile(args[2], args[3], config, policy);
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
        if (verify_json) {
            const json = try verifyJsonAlloc(allocator, report);
            defer allocator.free(json);
            try std.Io.File.stdout().writeStreamingAll(init.io, json);
            try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
        } else {
            std.debug.print("verified references={d} reachable={d} physical={d} orphan={d} temporary={d} missing={d} corrupt={d} unexpected={d} recovery_required={} incomplete_transactions={d} invalid_checkpoint_slots={d} checkpoint_image_fallback={} directory_sync_supported={} diagnostics={d}{s}\n", .{ report.current_references, report.unique_reachable, report.physical_objects, report.orphan_objects, report.stale_temporary, report.missing_objects, report.corrupt_objects, report.unexpected_entries, report.recovery_required, report.incomplete_transactions, report.invalid_checkpoint_slots, report.checkpoint_image_fallback, report.directory_sync_supported, report.diagnostic_count, if (report.diagnostics_truncated) " (truncated)" else "" });
            for (report.diagnostics[0..report.diagnostic_count]) |diagnostic| {
                std.debug.print("integrity {s}: {s}\n", .{ @tagName(diagnostic.kind), diagnostic.path[0..@as(usize, diagnostic.path_len)] });
            }
        }
        if (report.missing_objects != 0 or report.corrupt_objects != 0 or report.unexpected_entries != 0) return error.IntegrityCheckFailed;
        if (report.recovery_required) return error.RecoveryRequired;
        if (report.invalid_checkpoint_slots != 0 or report.checkpoint_image_fallback or report.stale_temporary != 0 or !report.directory_sync_supported) return error.Degraded;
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
    _ = @import("storage/version_event.zig");
    _ = @import("storage/version_state.zig");
    _ = @import("storage/compaction.zig");
    _ = @import("storage/maintenance.zig");
    _ = @import("storage/read_cache.zig");
    _ = @import("kokob.zig");
    _ = @import("sdk/query.zig");
    _ = @import("sdk/changes.zig");
    _ = @import("sdk/tree_manifest.zig");
    _ = @import("c_api.zig");
    _ = @import("storage/snapshot_registry.zig");
    _ = @import("storage/segment.zig");
    _ = @import("storage/transaction.zig");
    _ = @import("storage/recovery.zig");
    _ = @import("storage/checkpoint.zig");
    _ = @import("storage/checkpoint_image.zig");
    _ = @import("storage/version_checkpoint.zig");
    _ = @import("storage/format_inspector.zig");
    _ = @import("storage/durability.zig");
    _ = @import("storage/fault_simulator.zig");
    _ = @import("storage/backend.zig");
    _ = @import("storage/log_store.zig");
    _ = @import("engine.zig");
}


test "verify JSON includes status and bounded diagnostics" {
    var report: Engine.IntegrityReport = .{};
    report.current_references = 1;
    report.unique_reachable = 1;
    report.missing_objects = 1;
    report.diagnostic_count = 1;
    report.diagnostics[0].kind = .missing_object;
    @memcpy(report.diagnostics[0].path[0..6], "abcdef");
    report.diagnostics[0].path_len = 6;
    const json = try verifyJsonAlloc(std.testing.allocator, report);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"status\":\"corrupt\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"missing_objects\":1") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"kind\":\"missing_object\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"directory_sync_supported\":") != null);

    var degraded: Engine.IntegrityReport = .{};
    degraded.directory_sync_supported = false;
    const degraded_json = try verifyJsonAlloc(std.testing.allocator, degraded);
    defer std.testing.allocator.free(degraded_json);
    try std.testing.expect(std.mem.indexOf(u8, degraded_json, "\"status\":\"degraded\"") != null);
}


test "verify JSON reports recoverable checkpoint damage as degraded" {
    var report: Engine.IntegrityReport = .{};
    report.invalid_checkpoint_slots = 1;
    report.checkpoint_image_fallback = true;
    report.stale_temporary = 1;
    report.diagnostic_count = 1;
    report.diagnostics[0].kind = .invalid_checkpoint_slot;
    @memcpy(report.diagnostics[0].path[0..22], "state/checkpoint-0.bin");
    report.diagnostics[0].path_len = 22;
    const json = try verifyJsonAlloc(std.testing.allocator, report);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"status\":\"degraded\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"invalid_checkpoint_slots\":1") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"kind\":\"invalid_checkpoint_slot\"") != null);
}


test "verify JSON reports unsupported namespace durability as degraded" {
    var report: Engine.IntegrityReport = .{};
    report.directory_sync_supported = false;
    const json = try verifyJsonAlloc(std.testing.allocator, report);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"status\":\"degraded\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"directory_sync_supported\":false") != null);
}
