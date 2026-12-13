const std = @import("std");
const runtime = @import("runtime.zig");

fn latestSnapshotName(a: std.mem.Allocator, rt: *runtime.Runtime, current: []const u8) !?[]u8 {
    var request: @import("kokob").query.Request = .{};
    var latest: ?[]u8 = null;
    var latest_ordinal: u64 = 0;
    errdefer if (latest) |name| a.free(name);
    while (true) {
        var page = try rt.store.listVersionSnapshots(rt.namespace, request);
        defer page.deinit(a);
        for (page.items) |item| {
            if (std.mem.eql(u8, item.name.slice(), current)) continue;
            if (latest == null or item.ordinal > latest_ordinal) {
                if (latest) |name| a.free(name);
                latest = try a.dupe(u8, item.name.slice());
                latest_ordinal = item.ordinal;
            }
        }
        request.cursor = page.next orelse break;
    }
    return latest;
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 3) return error.InvalidArguments;
    const capture = args.len == 5 and std.mem.eql(u8, args[1], "capture-staged");
    const verify = args.len == 6 and std.mem.eql(u8, args[1], "verify-revision");
    const export_revision = args.len == 7 and std.mem.eql(u8, args[1], "export-revision");
    const history = args.len == 4 and std.mem.eql(u8, args[1], "history");
    const head = args.len == 4 and std.mem.eql(u8, args[1], "head");
    const diff = args.len == 5 and std.mem.eql(u8, args[1], "diff");
    const checkpoint = args.len == 6 and std.mem.eql(u8, args[1], "checkpoint-staged");
    const list = args.len == 3 and std.mem.eql(u8, args[1], "list");
    const inspect = args.len == 4 and std.mem.eql(u8, args[1], "inspect");
    const refs = args.len == 3 and std.mem.eql(u8, args[1], "refs");
    const ref_set = args.len == 6 and std.mem.eql(u8, args[1], "ref-set");
    const restore = args.len == 5 and std.mem.eql(u8, args[1], "restore");
    const automatic = (args.len == 7 or args.len == 8) and std.mem.eql(u8, args[1], "checkpoint");
    const profiled = automatic and args.len == 8;
    const preview = args.len == 6 and std.mem.eql(u8, args[1], "rollback-preview");
    const prepare = args.len == 8 and std.mem.eql(u8, args[1], "rollback-prepare");
    const recover = args.len == 6 and std.mem.eql(u8, args[1], "recover-inspect");
    const inspect_tx = args.len == 5 and std.mem.eql(u8, args[1], "rollback-inspect");
    if (!inspect_tx and !prepare and !recover and !preview and !automatic and !restore and !refs and !ref_set and !inspect and !capture and !verify and !export_revision and !history and !head and !diff and !checkpoint and !list) return error.InvalidArguments;
    if (automatic) {
        if (!std.mem.eql(u8, args[6], "--trusted-quiescent")) return error.InvalidArguments;
        if (profiled and !std.mem.eql(u8, args[7], "--profile")) return error.InvalidArguments;
        try @import("filesystem.zig").validateLayout(args[2], args[4], args[5]);
        try std.Io.Dir.cwd().createDir(init.io, args[5], .default_dir);
    }
    defer if (automatic) { std.Io.Dir.cwd().deleteDir(init.io, args[5]) catch {}; };
    var rt = if (capture or checkpoint or ref_set or automatic) try runtime.Runtime.open(init.gpa, init.io, args[2]) else try runtime.Runtime.openReadOnly(init.gpa, init.io, args[2]);
    defer rt.close();
    if (inspect_tx) {
        if (comptime @import("builtin").os.tag != .linux) return error.UnsupportedPlatform;
        const backend = @import("rollback_backend.zig").Backend{ .a = init.gpa, .io = init.io, .rt = &rt };
        const fd = try backend.lock(args[4]);
        defer backend.unlock(fd);
        const parsed = try @import("rollback_journal.zig").latest(init.gpa, init.io, args[3]);
        defer parsed.deinit();
        const decision = try @import("rollback_backend.zig").inspect(backend, parsed.value);
        try std.Io.File.stdout().writeStreamingAll(init.io, @tagName(decision));
        try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
        return;
    }
    if (automatic) {
        const filesystem = @import("filesystem.zig");
        const loader = @import("state_load.zig");
        const manifest = @import("manifest.zig");
        var profile: filesystem.CaptureProfile = .{};
        const latest_name = try latestSnapshotName(init.gpa, &rt, args[3]);
        defer if (latest_name) |name| init.gpa.free(name);
        var base: ?std.json.Parsed(manifest.Manifest) = null;
        defer if (base) |value| value.deinit();
        const base_load_start = std.Io.Clock.awake.now(init.io);
        if (latest_name) |name| base = try loader.load(init.gpa, &rt, name);
        if (profiled) profile.base_load_ns = @intCast(base_load_start.durationTo(std.Io.Clock.awake.now(init.io)).nanoseconds);
        const base_value = if (base) |value| value.value else null;
        const id = if (profiled)
            try filesystem.captureQuiescentWithBaseProfile(init.gpa, init.io, &rt, args[3], args[4], args[5], base_value, &profile)
        else
            try filesystem.captureQuiescentWithBase(init.gpa, init.io, &rt, args[3], args[4], args[5], base_value);
        if (profiled) {
            const json = try std.json.Stringify.valueAlloc(init.gpa, .{ .snapshot_id = std.fmt.bytesToHex(id.bytes, .lower), .profile = profile }, .{});
            defer init.gpa.free(json);
            try std.Io.File.stdout().writeStreamingAll(init.io, json);
            try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
            return;
        }
        const hex = std.fmt.bytesToHex(id.bytes, .lower);
        try std.Io.File.stdout().writeStreamingAll(init.io, &hex);
        try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
        return;
    }
    if (prepare) {
        const fs = @import("filesystem.zig");
        try fs.validateLayout(args[2], args[3], args[6]);
        try fs.validateLayout(args[2], args[3], args[7]);
        return @import("rollback.zig").prepare(init.gpa, init.io, &rt, args[3], args[4], args[5], args[6], args[7]);
    }
    if (recover) {
        const loader = @import("state_load.zig");
        const before = try loader.load(init.gpa, &rt, args[4]);
        defer before.deinit();
        const after = try loader.load(init.gpa, &rt, args[5]);
        defer after.deinit();
        const state = try @import("recovery_state.zig").classify(init.gpa, init.io, args[3], before.value, after.value);
        try std.Io.File.stdout().writeStreamingAll(init.io, @tagName(state));
        try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
        return;
    }
    if (preview) {
        const count = try @import("rollback.zig").preview(init.gpa, init.io, &rt, args[3], args[4], args[5]);
        const json = try std.json.Stringify.valueAlloc(init.gpa, .{ .changes = count, .workspace_matches = true }, .{});
        defer init.gpa.free(json);
        try std.Io.File.stdout().writeStreamingAll(init.io, json);
        try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
        return;
    }
    if (restore) return @import("filesystem.zig").restoreFresh(init.gpa, init.io, &rt, args[3], args[4]);
    if (ref_set) {
        var expected: ?@import("kokob").ids.SnapshotId = null;
        if (!std.mem.eql(u8, args[5], "--create")) {
            if (args[5].len != 32) return error.InvalidIdentity;
            var id: @import("kokob").ids.SnapshotId = undefined;
            _ = try std.fmt.hexToBytes(&id.bytes, args[5]);
            expected = id;
        }
        return @import("refs.zig").set(init.gpa, &rt, args[3], args[4], expected);
    }
    if (refs) {
        var req: @import("kokob").query.Request = .{};
        while (true) {
            var page = try rt.store.listTags(rt.namespace, req);
            defer page.deinit(init.gpa);
            for (page.items) |item| {
                const id = switch (item.target) { .snapshot => |id| id, else => continue };
                const json = try std.json.Stringify.valueAlloc(init.gpa, .{ .name = item.name.slice(), .snapshot = std.fmt.bytesToHex(id.bytes, .lower) }, .{});
                defer init.gpa.free(json);
                try std.Io.File.stdout().writeStreamingAll(init.io, json);
                try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
            }
            req.cursor = page.next orelse break;
        }
        return;
    }
    if (checkpoint) {
        // JSON input is explicit and bounded; staging is owned by the caller.
        const source = @import("state_capture.zig");
        if (args[4].len > 65536 or !std.mem.eql(u8, args[5], "--immutable-staging")) return error.InvalidArguments;
        const parsed = try std.json.parseFromSlice([]source.Source, init.gpa, args[4], .{});
        defer parsed.deinit();
        const id = try source.capture(init.gpa, &rt, args[3], parsed.value);
        const hex = std.fmt.bytesToHex(id.bytes, .lower);
        try std.Io.File.stdout().writeStreamingAll(init.io, &hex);
        try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
        return;
    }
    if (list) {
        var req: @import("kokob").query.Request = .{};
        while (true) {
            var page = try rt.store.listVersionSnapshots(rt.namespace, req);
            defer page.deinit(init.gpa);
            for (page.items) |item| {
                const json = try std.json.Stringify.valueAlloc(init.gpa, .{ .name = item.name.slice(), .count = item.count, .id = std.fmt.bytesToHex(item.id.bytes, .lower) }, .{});
                defer init.gpa.free(json);
                try std.Io.File.stdout().writeStreamingAll(init.io, json);
                try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
            }
            req.cursor = page.next orelse break;
        }
        return;
    }
    if (inspect) {
        const parsed = try @import("state_load.zig").load(init.gpa, &rt, args[3]);
        defer parsed.deinit();
        const json = try std.json.Stringify.valueAlloc(init.gpa, parsed.value, .{});
        defer init.gpa.free(json);
        try std.Io.File.stdout().writeStreamingAll(init.io, json);
        try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
        return;
    }
    if (diff) {
        const loader = @import("state_load.zig");
        const before = try loader.load(init.gpa, &rt, args[3]);
        defer before.deinit();
        const after = try loader.load(init.gpa, &rt, args[4]);
        defer after.deinit();
        const rows = try @import("diff.zig").compare(init.gpa, before.value, after.value);
        defer init.gpa.free(rows);
        const json = try std.json.Stringify.valueAlloc(init.gpa, rows, .{});
        defer init.gpa.free(json);
        try std.Io.File.stdout().writeStreamingAll(init.io, json);
        try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
        return;
    }
    if (history) {
        const revisions = try rt.history(args[3]);
        defer rt.freeHistory(revisions);
        for (revisions) |id| {
            const hex = std.fmt.bytesToHex(id.bytes, .lower);
            try std.Io.File.stdout().writeStreamingAll(init.io, &hex);
            try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
        }
        return;
    }
    if (head) {
        var revision = try rt.head(args[3]);
        defer revision.deinit(init.gpa);
        const hex = std.fmt.bytesToHex(revision.id.bytes, .lower);
        try std.Io.File.stdout().writeStreamingAll(init.io, &hex);
        try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
        return;
    }
    if (verify) return rt.verifyRevision(init.gpa, args[3], args[4], args[5]);
    if (export_revision) return rt.exportVerified(init.gpa, args[3], args[4], args[5], args[6]);
    const revision = try rt.capture(args[3], args[4]);
    const hex = std.fmt.bytesToHex(revision.bytes, .lower);
    try std.Io.File.stdout().writeStreamingAll(init.io, &hex);
    try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
}
