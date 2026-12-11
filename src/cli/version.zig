const std = @import("std");
const engine_mod = @import("../engine.zig");
const Engine = engine_mod.Engine;
const ev = engine_mod.version_event;
const ids = @import("../core/ids.zig");

fn printJson(init: std.process.Init, value: anytype) !void {
    const bytes = try std.json.Stringify.valueAlloc(init.gpa, value, .{});
    defer init.gpa.free(bytes);
    try std.Io.File.stdout().writeStreamingAll(init.io, bytes);
    try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
}
fn eq(a: []const u8, b: []const u8) bool { return std.mem.eql(u8, a, b); }
fn id(text: []const u8) ![16]u8 {
    if (text.len != 32) return error.InvalidVersionId;
    var result: [16]u8 = undefined;
    for (&result, 0..) |*byte, i| {
        byte.* = ((try nibble(text[i*2])) << 4) | (try nibble(text[i*2+1]));
    }
    return result;
}
fn nibble(c: u8) !u8 {
    return switch (c) { '0'...'9' => c-'0', 'a'...'f' => c-'a'+10, else => error.InvalidVersionId };
}
fn metadata(init: std.process.Init, args: anytype, i: usize) ![]u8 {
    if (args.len <= i) return init.gpa.alloc(u8, 0);
    return std.Io.Dir.cwd().readFileAlloc(init.io, args[i], init.gpa, .limited(ev.max_metadata));
}
fn hexOptional(v: ?ids.RevisionId) ?[32]u8 {
    return if (v) |r| std.fmt.bytesToHex(r.bytes, .lower) else null;
}
fn blobHex(v: ?ids.BlobId) ?[64]u8 {
    return if (v) |b| std.fmt.bytesToHex(b.sha256, .lower) else null;
}
const Named = struct { name: []const u8, id: [32]u8 };
fn lessName(_: void, a: Named, b: Named) bool { return std.mem.order(u8, a.name, b.name) == .lt; }
fn revisionJson(init: std.process.Init, engine: *Engine, rev: engine_mod.version.Revision) !void {
    _ = engine;
    const meta = try init.gpa.alloc(u8, rev.metadata.len*2);
    defer init.gpa.free(meta);
    const alphabet = "0123456789abcdef";
    for (rev.metadata, 0..) |byte, i| { meta[i*2] = alphabet[byte >> 4]; meta[i*2+1] = alphabet[byte & 15]; }
    try printJson(init, .{ .revision = std.fmt.bytesToHex(rev.id.bytes, .lower), .object = std.fmt.bytesToHex(rev.object.bytes, .lower),
        .parent = hexOptional(rev.parent), .blob = blobHex(rev.blob), .ordinal = rev.ordinal, .metadata_hex = meta });
}

pub fn run(init: std.process.Init, args: anytype) !void {
    if (args.len < 4) return error.InvalidArguments;
    const root = args[2]; const command = args[3]; const a = init.gpa;
    const read_only = eq(command, "namespaces") or eq(command, "objects") or eq(command, "history") or eq(command, "head") or
        eq(command, "revision") or eq(command, "get") or eq(command, "get-revision") or eq(command, "snapshots") or
        eq(command, "tags") or eq(command, "snapshot-info") or eq(command, "diff") or eq(command, "diff-snapshots") or eq(command, "export");
    var engine = if (read_only) try Engine.openReadOnly(a, init.io, root) else try Engine.open(a, init.io, root);
    defer engine.deinit();
    if (eq(command, "namespace")) {
        if (args.len != 5) return error.InvalidArguments;
        const ns = try engine.createNamespace(args[4]);
        try printJson(init, .{ .namespace = std.fmt.bytesToHex(ns.bytes, .lower) });
    } else if (eq(command, "namespaces")) {
        if (args.len != 4) return error.InvalidArguments;
        var list: std.ArrayList(Named) = .empty; defer list.deinit(a);
        var it = engine.versions.namespaces.valueIterator();
        while (it.next()) |ns| try list.append(a, .{ .name = ns.name, .id = std.fmt.bytesToHex(ns.id.bytes, .lower) });
        std.mem.sort(Named, list.items, {}, lessName);
        try printJson(init, list.items);
    } else if (eq(command, "put") or eq(command, "put-loose")) {
        if (args.len < 7 or args.len > 8) return error.InvalidArguments;
        const meta = try metadata(init, args, 7); defer a.free(meta);
        const rev = try engine.putRevisionFile(ev.namespaceId(args[4]), args[5], args[6], meta, eq(command, "put"));
        try printJson(init, .{ .revision = std.fmt.bytesToHex(rev.bytes, .lower) });
    } else if (eq(command, "delete")) {
        if (args.len < 6 or args.len > 7) return error.InvalidArguments;
        const meta = try metadata(init, args, 6); defer a.free(meta);
        const rev = try engine.deleteVersionObject(ev.namespaceId(args[4]), args[5], meta);
        try printJson(init, .{ .revision = std.fmt.bytesToHex(rev.bytes, .lower) });
    } else if (eq(command, "objects")) {
        if (args.len != 5) return error.InvalidArguments;
        const ns = ev.namespaceId(args[4]);
        if (!engine.versions.namespaces.contains(ns.bytes)) return error.NamespaceNotFound;
        const Row = struct { name: []const u8, object: [32]u8, head: ?[32]u8, last: ?[32]u8 };
        var list: std.ArrayList(Row) = .empty; defer list.deinit(a);
        var it = engine.versions.objects.valueIterator();
        while (it.next()) |obj| if (eq(&obj.namespace.bytes, &ns.bytes)) {
            try list.append(a, .{ .name = obj.name, .object = std.fmt.bytesToHex(obj.id.bytes, .lower), .head = hexOptional(obj.head), .last = hexOptional(obj.last) });
        };
        const Sort = struct { fn less(_: void, x: Row, y: Row) bool { return std.mem.order(u8, x.name, y.name) == .lt; } };
        std.mem.sort(Row, list.items, {}, Sort.less);
        try printJson(init, list.items);
    } else if (eq(command, "history")) {
        if (args.len != 6) return error.InvalidArguments;
        const history = try engine.versions.history(a, ev.objectId(ev.namespaceId(args[4]), args[5])); defer a.free(history);
        const Row = struct { revision: [32]u8, parent: ?[32]u8, blob: ?[64]u8, ordinal: u64 };
        const rows = try a.alloc(Row, history.len); defer a.free(rows);
        for (history, 0..) |rid, i| {
            const rev = engine.versions.revisions.get(rid.bytes).?;
            rows[i] = .{ .revision = std.fmt.bytesToHex(rid.bytes, .lower), .parent = hexOptional(rev.parent), .blob = blobHex(rev.blob), .ordinal = rev.ordinal };
        }
        try printJson(init, rows);
    } else if (eq(command, "head")) {
        if (args.len != 6) return error.InvalidArguments;
        const rev = engine.versions.head(ev.namespaceId(args[4]), args[5]) orelse return error.ObjectNotFound;
        try revisionJson(init, &engine, rev);
    } else if (eq(command, "revision")) {
        if (args.len != 5) return error.InvalidArguments;
        const rev = engine.versions.revisions.get(try id(args[4])) orelse return error.RevisionNotFound;
        try revisionJson(init, &engine, rev);
    } else if (eq(command, "get")) {
        if (args.len != 7) return error.InvalidArguments;
        try engine.exportVersionHead(ev.namespaceId(args[4]), args[5], args[6]);
    } else if (eq(command, "get-revision")) {
        if (args.len != 6) return error.InvalidArguments;
        try engine.exportRevision(.{ .bytes = try id(args[4]) }, args[5]);
    } else if (eq(command, "restore-revision")) {
        if (args.len != 7) return error.InvalidArguments;
        const rev = try engine.restoreRevision(ev.namespaceId(args[4]), args[5], .{ .bytes = try id(args[6]) });
        try printJson(init, .{ .revision = std.fmt.bytesToHex(rev.bytes, .lower) });
    } else if (eq(command, "snapshot")) {
        if (args.len < 6 or args.len > 7) return error.InvalidArguments;
        const meta = try metadata(init, args, 6); defer a.free(meta);
        const snap = try engine.createVersionSnapshot(ev.namespaceId(args[4]), args[5], null, meta);
        try printJson(init, .{ .snapshot = std.fmt.bytesToHex(snap.bytes, .lower) });
    } else if (eq(command, "snapshot-set")) {
        if (args.len < 7 or args.len-6 > ev.max_snapshot_items) return error.InvalidArguments;
        const items = try a.alloc(ev.Item, args.len-6); defer a.free(items);
        for (args[6..], 0..) |text_id, i| {
            const rev = engine.versions.revisions.get(try id(text_id)) orelse return error.RevisionNotFound;
            items[i] = .{ .object = rev.object, .revision = rev.id };
        }
        const snap = try engine.createVersionSnapshot(ev.namespaceId(args[4]), args[5], items, "");
        try printJson(init, .{ .snapshot = std.fmt.bytesToHex(snap.bytes, .lower) });
    } else if (eq(command, "snapshots")) {
        if (args.len != 5) return error.InvalidArguments;
        const ns = ev.namespaceId(args[4]);
        if (!engine.versions.namespaces.contains(ns.bytes)) return error.NamespaceNotFound;
        var list: std.ArrayList(Named) = .empty; defer list.deinit(a);
        var it = engine.versions.snapshots.valueIterator();
        while (it.next()) |snap| if (eq(&snap.namespace.bytes, &ns.bytes)) {
            try list.append(a, .{ .name = snap.name, .id = std.fmt.bytesToHex(snap.id.bytes, .lower) });
        };
        std.mem.sort(Named, list.items, {}, lessName);
        try printJson(init, list.items);
    } else if (eq(command, "snapshot-info")) {
        if (args.len != 6) return error.InvalidArguments;
        const snap = engine.versions.snapshots.get(ev.snapshotId(ev.namespaceId(args[4]), args[5]).bytes) orelse return error.SnapshotNotFound;
        const Row = struct { object: [32]u8, revision: [32]u8 };
        const items = try a.alloc(Row, snap.count()); defer a.free(items);
        for (items, 0..) |*row, i| {
            const item = snap.item(i);
            row.* = .{ .object = std.fmt.bytesToHex(item.object.bytes, .lower), .revision = std.fmt.bytesToHex(item.revision.bytes, .lower) };
        }
        const meta = try a.alloc(u8, snap.metadata.len*2); defer a.free(meta);
        const alphabet = "0123456789abcdef";
        for (snap.metadata, 0..) |byte, i| { meta[i*2] = alphabet[byte >> 4]; meta[i*2+1] = alphabet[byte & 15]; }
        try printJson(init, .{ .snapshot = std.fmt.bytesToHex(snap.id.bytes, .lower), .name = snap.name, .full = snap.full, .ordinal = snap.ordinal, .metadata_hex = meta, .items = items });
    } else if (eq(command, "restore")) {
        if (args.len != 6) return error.InvalidArguments;
        try engine.restoreVersionSnapshot(ev.snapshotId(ev.namespaceId(args[4]), args[5]));
    } else if (eq(command, "tag")) {
        if (args.len != 8) return error.InvalidArguments;
        const target_id = try id(args[7]);
        const target: ev.Target = if (eq(args[6], "revision")) .{ .revision = .{ .bytes = target_id } } else if (eq(args[6], "snapshot")) .{ .snapshot = .{ .bytes = target_id } } else return error.InvalidArguments;
        try engine.setVersionTag(ev.namespaceId(args[4]), args[5], target);
    } else if (eq(command, "untag")) {
        if (args.len != 6) return error.InvalidArguments;
        try engine.setVersionTag(ev.namespaceId(args[4]), args[5], null);
    } else if (eq(command, "tags")) {
        if (args.len != 5) return error.InvalidArguments;
        const ns = ev.namespaceId(args[4]);
        if (!engine.versions.namespaces.contains(ns.bytes)) return error.NamespaceNotFound;
        const Row = struct { name: []const u8, kind: []const u8, target: [32]u8 };
        var rows: std.ArrayList(Row) = .empty; defer rows.deinit(a);
        var it = engine.versions.tags.valueIterator();
        while (it.next()) |tag| {
            if (!eq(&tag.namespace.bytes, &ns.bytes)) continue;
            const target = switch (tag.target) { .revision => |v| v.bytes, .snapshot => |v| v.bytes };
            try rows.append(a, .{ .name = tag.name, .kind = @tagName(tag.target), .target = std.fmt.bytesToHex(target, .lower) });
        }
        const Sort = struct { fn less(_: void, x: Row, y: Row) bool { return std.mem.order(u8, x.name, y.name) == .lt; } };
        std.mem.sort(Row, rows.items, {}, Sort.less);
        try printJson(init, rows.items);
    } else if (eq(command, "diff")) {
        if (args.len != 6) return error.InvalidArguments;
        try printJson(init, try engine.versions.diff(.{ .bytes = try id(args[4]) }, .{ .bytes = try id(args[5]) }));
    } else if (eq(command, "diff-snapshots")) {
        if (args.len != 7) return error.InvalidArguments;
        const ns = ev.namespaceId(args[4]);
        try printJson(init, try engine.versions.diffSnapshots(ev.snapshotId(ns, args[5]), ev.snapshotId(ns, args[6])));
    } else if (eq(command, "export")) {
        if (args.len != 5) return error.InvalidArguments;
        try engine.exportVersionBundle(args[4]);
    } else if (eq(command, "import")) {
        if (args.len != 5) return error.InvalidArguments;
        try engine.importVersionBundle(args[4]);
    } else return error.InvalidArguments;
}
