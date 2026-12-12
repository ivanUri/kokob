const std = @import("std");
const Engine = @import("../engine.zig").Engine;
const maintenance = @import("../storage/maintenance.zig");
const ids = @import("../core/ids.zig");

fn eq(a: []const u8, b: []const u8) bool { return std.mem.eql(u8, a, b); }
fn json(init: std.process.Init, value: anytype) !void {
    const bytes = try std.json.Stringify.valueAlloc(init.gpa, value, .{});
    defer init.gpa.free(bytes);
    try std.Io.File.stdout().writeStreamingAll(init.io, bytes);
    try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
}
fn parseMode(cmd: []const u8) ?maintenance.Mode {
    if (eq(cmd, "gc")) return .gc;
    if (eq(cmd, "cleanup")) return .cleanup;
    if (eq(cmd, "compact")) return .compact;
    return null;
}
pub fn run(init: std.process.Init, args: anytype) !void {
    if (args.len < 4) return error.InvalidArguments;
    const root = args[2];
    const command = args[3];
    const a = init.gpa;
    if (parseMode(command)) |mode| {
        if (args.len == 4) {
            var engine = try Engine.openReadOnly(a, init.io, root); defer engine.deinit();
            var draft = try maintenance.plan(&engine, mode); defer draft.deinit();
            const Row = struct { path: []const u8, before_bytes: u64, after_bytes: u64, before_sha256: [64]u8, after_sha256: ?[64]u8 };
            const rows = try a.alloc(Row, draft.actions.items.len); defer a.free(rows);
            for (draft.actions.items, 0..) |action, i| rows[i] = .{
                .path = action.path, .before_bytes = action.before_bytes, .after_bytes = action.after_bytes,
                .before_sha256 = std.fmt.bytesToHex(action.before_hash, .lower),
                .after_sha256 = if (mode == .compact) std.fmt.bytesToHex(action.after_hash, .lower) else null,
            };
            try json(init, .{ .mode = @tagName(mode), .dry_run = true, .apply_supported = Engine.directorySyncSupported(),
                .token = draft.token, .reclaim_bytes = draft.reclaim_bytes, .growth_bytes = draft.growth_bytes, .actions = rows });
            return;
        }
        if (args.len != 6 or !eq(args[4], "--apply")) return error.InvalidArguments;
        if (!Engine.directorySyncSupported()) return error.DirectorySyncUnsupported;
        var engine = try Engine.open(a, init.io, root); defer engine.deinit();
        const result = try maintenance.apply(&engine, mode, args[5]);
        try json(init, .{ .mode = @tagName(mode), .dry_run = false, .result = result });
        return;
    }
    if (eq(command, "pins")) {
        if (args.len != 4) return error.InvalidArguments;
        var engine = try Engine.openReadOnly(a, init.io, root); defer engine.deinit();
        const list = try a.alloc([64]u8, engine.versions.pins.count()); defer a.free(list);
        var it = engine.versions.pins.keyIterator();
        var i: usize = 0;
        while (it.next()) |digest| : (i += 1) list[i] = std.fmt.bytesToHex(digest.*, .lower);
        const Sort = struct { fn less(_: void, x: [64]u8, y: [64]u8) bool { return std.mem.order(u8, &x, &y) == .lt; } };
        std.mem.sort([64]u8, list, {}, Sort.less);
        try json(init, list);
        return;
    }
    if (eq(command, "pin") or eq(command, "unpin")) {
        if (args.len != 5) return error.InvalidArguments;
        const id = try ids.BlobId.fromHex(args[4]);
        var engine = try Engine.open(a, init.io, root); defer engine.deinit();
        try engine.setBlobPin(id, eq(command, "pin"));
        try json(init, .{ .blob = args[4], .pinned = eq(command, "pin") });
        return;
    }
    if (eq(command, "repair-checkpoints") or eq(command, "recover-tail")) {
        if (args.len != 5 or !eq(args[4], "--apply")) return error.InvalidArguments;
        if (!Engine.directorySyncSupported()) return error.DirectorySyncUnsupported;
        // Writable open performs only the existing supported final-tail recovery.
        var engine = try Engine.open(a, init.io, root); defer engine.deinit();
        if (eq(command, "repair-checkpoints")) try maintenance.repairCheckpoints(&engine);
        const report = try engine.verifyInventory();
        try json(init, .{ .recovery_required = report.recovery_required, .invalid_checkpoint_slots = report.invalid_checkpoint_slots,
            .checkpoint_image_fallback = report.checkpoint_image_fallback, .missing_objects = report.missing_objects, .corrupt_objects = report.corrupt_objects,
            .unexpected_entries = report.unexpected_entries });
        if (report.recovery_required or report.missing_objects != 0 or report.corrupt_objects != 0 or report.unexpected_entries != 0) return error.MaintenanceIntegrityBlocked;
        return;
    }
    if (eq(command, "repair-blob")) {
        if (args.len != 7 or !eq(args[6], "--apply")) return error.InvalidArguments;
        if (!Engine.directorySyncSupported()) return error.DirectorySyncUnsupported;
        const id = try ids.BlobId.fromHex(args[4]);
        var engine = try Engine.open(a, init.io, root); defer engine.deinit();
        try maintenance.repairBlob(&engine, id, args[5]);
        try json(init, .{ .blob = args[4], .loose_verified = true, .full_store_verified = false });
        return;
    }
    if (eq(command, "migrate-blob")) {
        if ((args.len != 6 and args.len != 7) or !eq(args[5], "--apply") or (args.len == 7 and !eq(args[6], "--retire-loose"))) return error.InvalidArguments;
        if (!Engine.directorySyncSupported()) return error.DirectorySyncUnsupported;
        const id = try ids.BlobId.fromHex(args[4]);
        var engine = try Engine.open(a, init.io, root); defer engine.deinit();
        try maintenance.migrateLoose(&engine, id, args.len == 7);
        try json(init, .{ .blob = args[4], .packed_verified = true, .loose_retired = args.len == 7 });
        return;
    }
    return error.InvalidArguments;
}
