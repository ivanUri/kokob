const std = @import("std");
const sdk = @import("../kokob.zig");
const Store = sdk.Store;
const ids = sdk.ids;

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
    return std.Io.Dir.cwd().readFileAlloc(init.io, args[i], init.gpa, .limited(sdk.max_metadata_bytes));
}
fn hexOptional(v: ?ids.RevisionId) ?[32]u8 {
    return if (v) |r| std.fmt.bytesToHex(r.bytes, .lower) else null;
}
fn blobHex(v: ?ids.BlobId) ?[64]u8 {
    return if (v) |b| std.fmt.bytesToHex(b.sha256, .lower) else null;
}
const Named = struct { name: []const u8, id: [32]u8 };
fn lessName(_: void, a: Named, b: Named) bool { return std.mem.order(u8, a.name, b.name) == .lt; }
fn revisionJson(init: std.process.Init, rev: sdk.OwnedRevision) !void {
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
    var store = if (read_only) try Store.openReadOnly(a, init.io, root, .{}) else try Store.open(a, init.io, root, .{});
    defer store.close();
    if (eq(command, "namespace")) {
        if (args.len != 5) return error.InvalidArguments;
        const ns = try store.namespace(args[4]);
        try printJson(init, .{ .namespace = std.fmt.bytesToHex(ns.bytes, .lower) });
    } else if (eq(command, "namespaces")) {
        if (args.len != 4) return error.InvalidArguments;
        var list: std.ArrayList(Named) = .empty; defer list.deinit(a);
        var req: sdk.query.Request = .{ .limit = sdk.query.max_page_size };
        while (true) {
            var page = try store.listNamespaces(req); defer page.deinit(a);
            for (page.items) |ns| try list.append(a, .{ .name = try init.arena.allocator().dupe(u8, ns.name.slice()), .id = std.fmt.bytesToHex(ns.id.bytes, .lower) });
            req.cursor = page.next orelse break;
        }
        std.mem.sort(Named, list.items, {}, lessName);
        try printJson(init, list.items);
    } else if (eq(command, "put") or eq(command, "put-loose")) {
        if (args.len < 7 or args.len > 8) return error.InvalidArguments;
        const meta = try metadata(init, args, 7); defer a.free(meta);
        const rev = try store.putRevision(Store.namespaceId(args[4]), args[5], args[6], meta, eq(command, "put"));
        try printJson(init, .{ .revision = std.fmt.bytesToHex(rev.bytes, .lower) });
    } else if (eq(command, "delete")) {
        if (args.len < 6 or args.len > 7) return error.InvalidArguments;
        const meta = try metadata(init, args, 6); defer a.free(meta);
        const rev = try store.deleteRevision(Store.namespaceId(args[4]), args[5], meta);
        try printJson(init, .{ .revision = std.fmt.bytesToHex(rev.bytes, .lower) });
    } else if (eq(command, "objects")) {
        if (args.len != 5) return error.InvalidArguments;
        const ns = Store.namespaceId(args[4]);
        const Row = struct { name: []const u8, object: [32]u8, head: ?[32]u8, last: ?[32]u8 };
        var list: std.ArrayList(Row) = .empty; defer list.deinit(a);
        var req: sdk.query.Request = .{ .limit = sdk.query.max_page_size };
        while (true) {
            var page = try store.listObjects(ns, req); defer page.deinit(a);
            for (page.items) |obj| try list.append(a, .{ .name = try init.arena.allocator().dupe(u8, obj.name.slice()), .object = std.fmt.bytesToHex(obj.id.bytes, .lower), .head = hexOptional(obj.head), .last = hexOptional(obj.last) });
            req.cursor = page.next orelse break;
        }
        const Sort = struct { fn less(_: void, x: Row, y: Row) bool { return std.mem.order(u8, x.name, y.name) == .lt; } };
        std.mem.sort(Row, list.items, {}, Sort.less);
        try printJson(init, list.items);
    } else if (eq(command, "history")) {
        if (args.len != 6) return error.InvalidArguments;
        const history = try store.revisionHistory(Store.namespaceId(args[4]), args[5]); defer store.freeHistory(history);
        const Row = struct { revision: [32]u8, parent: ?[32]u8, blob: ?[64]u8, ordinal: u64 };
        const rows = try a.alloc(Row, history.len); defer a.free(rows);
        for (history, 0..) |rid, i| {
            var rev = try store.getRevision(rid); defer rev.deinit(a);
            rows[i] = .{ .revision = std.fmt.bytesToHex(rid.bytes, .lower), .parent = hexOptional(rev.parent), .blob = blobHex(rev.blob), .ordinal = rev.ordinal };
        }
        try printJson(init, rows);
    } else if (eq(command, "head")) {
        if (args.len != 6) return error.InvalidArguments;
        var rev = try store.getHead(Store.namespaceId(args[4]), args[5]); defer rev.deinit(a);
        try revisionJson(init, rev);
    } else if (eq(command, "revision")) {
        if (args.len != 5) return error.InvalidArguments;
        var rev = try store.getRevision(.{ .bytes = try id(args[4]) }); defer rev.deinit(a);
        try revisionJson(init, rev);
    } else if (eq(command, "get")) {
        if (args.len != 7) return error.InvalidArguments;
        try store.exportHead(Store.namespaceId(args[4]), args[5], args[6]);
    } else if (eq(command, "get-revision")) {
        if (args.len != 6) return error.InvalidArguments;
        try store.exportRevision(.{ .bytes = try id(args[4]) }, args[5]);
    } else if (eq(command, "restore-revision")) {
        if (args.len != 7) return error.InvalidArguments;
        const rev = try store.restoreRevision(Store.namespaceId(args[4]), args[5], .{ .bytes = try id(args[6]) });
        try printJson(init, .{ .revision = std.fmt.bytesToHex(rev.bytes, .lower) });
    } else if (eq(command, "snapshot")) {
        if (args.len < 6 or args.len > 7) return error.InvalidArguments;
        const meta = try metadata(init, args, 6); defer a.free(meta);
        const snap = try store.snapshot(Store.namespaceId(args[4]), args[5], null, meta);
        try printJson(init, .{ .snapshot = std.fmt.bytesToHex(snap.bytes, .lower) });
    } else if (eq(command, "snapshot-set")) {
        if (args.len < 7 or args.len-6 > sdk.max_snapshot_items) return error.InvalidArguments;
        const items = try a.alloc(sdk.Item, args.len-6); defer a.free(items);
        for (args[6..], 0..) |text_id, i| {
            var rev = try store.getRevision(.{ .bytes = try id(text_id) }); defer rev.deinit(a);
            items[i] = .{ .object = rev.object, .revision = rev.id };
        }
        const snap = try store.snapshot(Store.namespaceId(args[4]), args[5], items, "");
        try printJson(init, .{ .snapshot = std.fmt.bytesToHex(snap.bytes, .lower) });
    } else if (eq(command, "snapshots")) {
        if (args.len != 5) return error.InvalidArguments;
        const ns = Store.namespaceId(args[4]);
        var list: std.ArrayList(Named) = .empty; defer list.deinit(a);
        var req: sdk.query.Request = .{ .limit = sdk.query.max_page_size };
        while (true) {
            var page = try store.listVersionSnapshots(ns, req); defer page.deinit(a);
            for (page.items) |snap| try list.append(a, .{ .name = try init.arena.allocator().dupe(u8, snap.name.slice()), .id = std.fmt.bytesToHex(snap.id.bytes, .lower) });
            req.cursor = page.next orelse break;
        }
        std.mem.sort(Named, list.items, {}, lessName);
        try printJson(init, list.items);
    } else if (eq(command, "snapshot-info")) {
        if (args.len != 6) return error.InvalidArguments;
        const snap = try store.getVersionSnapshot(Store.snapshotId(Store.namespaceId(args[4]), args[5]));
        const Row = struct { object: [32]u8, revision: [32]u8 };
        const items = try a.alloc(Row, snap.count); defer a.free(items);
        var offset: usize = 0;
        var req: sdk.query.Request = .{ .limit = sdk.query.max_page_size };
        while (true) {
            var page = try store.snapshotMembers(snap.id, req); defer page.deinit(a);
            for (page.items) |item| {
                if (offset >= items.len) return error.InvalidSnapshotCount;
                items[offset] = .{ .object = std.fmt.bytesToHex(item.object.bytes, .lower), .revision = std.fmt.bytesToHex(item.revision.bytes, .lower) };
                offset += 1;
            }
            req.cursor = page.next orelse break;
        }
        if (offset != items.len) return error.InvalidSnapshotCount;
        const metadata_bytes = try store.getSnapshotMetadata(snap.id); defer store.freeBytes(metadata_bytes);
        const meta = try a.alloc(u8, metadata_bytes.len*2); defer a.free(meta);
        const alphabet = "0123456789abcdef";
        for (metadata_bytes, 0..) |byte, i| { meta[i*2] = alphabet[byte >> 4]; meta[i*2+1] = alphabet[byte & 15]; }
        try printJson(init, .{ .snapshot = std.fmt.bytesToHex(snap.id.bytes, .lower), .name = snap.name.slice(), .full = snap.full, .ordinal = snap.ordinal, .metadata_hex = meta, .items = items });
    } else if (eq(command, "restore")) {
        if (args.len != 6) return error.InvalidArguments;
        try store.restore(Store.snapshotId(Store.namespaceId(args[4]), args[5]));
    } else if (eq(command, "tag")) {
        if (args.len != 8) return error.InvalidArguments;
        const target_id = try id(args[7]);
        const target: sdk.Target = if (eq(args[6], "revision")) .{ .revision = .{ .bytes = target_id } } else if (eq(args[6], "snapshot")) .{ .snapshot = .{ .bytes = target_id } } else return error.InvalidArguments;
        try store.tag(Store.namespaceId(args[4]), args[5], target);
    } else if (eq(command, "untag")) {
        if (args.len != 6) return error.InvalidArguments;
        try store.tag(Store.namespaceId(args[4]), args[5], null);
    } else if (eq(command, "tags")) {
        if (args.len != 5) return error.InvalidArguments;
        const ns = Store.namespaceId(args[4]);
        const Row = struct { name: []const u8, kind: []const u8, target: [32]u8 };
        var rows: std.ArrayList(Row) = .empty; defer rows.deinit(a);
        var req: sdk.query.Request = .{ .limit = sdk.query.max_page_size };
        while (true) {
            var page = try store.listTags(ns, req); defer page.deinit(a);
            for (page.items) |tag| {
                const target = switch (tag.target) { .revision => |v| v.bytes, .snapshot => |v| v.bytes };
                try rows.append(a, .{ .name = try init.arena.allocator().dupe(u8, tag.name.slice()), .kind = @tagName(tag.target), .target = std.fmt.bytesToHex(target, .lower) });
            }
            req.cursor = page.next orelse break;
        }
        const Sort = struct { fn less(_: void, x: Row, y: Row) bool { return std.mem.order(u8, x.name, y.name) == .lt; } };
        std.mem.sort(Row, rows.items, {}, Sort.less);
        try printJson(init, rows.items);
    } else if (eq(command, "diff")) {
        if (args.len != 6) return error.InvalidArguments;
        try printJson(init, try store.diff(.{ .bytes = try id(args[4]) }, .{ .bytes = try id(args[5]) }));
    } else if (eq(command, "diff-snapshots")) {
        if (args.len != 7) return error.InvalidArguments;
        const ns = Store.namespaceId(args[4]);
        try printJson(init, try store.diffSnapshots(Store.snapshotId(ns, args[5]), Store.snapshotId(ns, args[6])));
    } else if (eq(command, "export")) {
        if (args.len != 5) return error.InvalidArguments;
        try store.exportBundle(args[4]);
    } else if (eq(command, "import")) {
        if (args.len != 5) return error.InvalidArguments;
        try store.importBundle(args[4]);
    } else return error.InvalidArguments;
}
