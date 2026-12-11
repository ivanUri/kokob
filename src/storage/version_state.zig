const std = @import("std");
const ids = @import("../core/ids.zig");
const ev = @import("version_event.zig");
const A = ev.A;
const Id = ev.Id;
pub const wal_operation: u8 = 4;
pub const wal_import: u8 = 5;
pub const max_events = 65536;
pub const max_journal_bytes = 32 * 1024 * 1024;
pub const Namespace = struct { id: ids.NamespaceId, name: []const u8 };
pub const Object = struct { id: ids.ObjectId, namespace: ids.NamespaceId, name: []const u8, head: ?ids.RevisionId = null, last: ?ids.RevisionId = null };
pub const Revision = struct { id: ids.RevisionId, object: ids.ObjectId, parent: ?ids.RevisionId, blob: ?ids.BlobId, metadata: []const u8, ordinal: u64 };
pub const Snapshot = struct {
    id: ids.SnapshotId, namespace: ids.NamespaceId, name: []const u8, full: bool, metadata: []const u8, items: []const u8, ordinal: u64,
    pub fn count(self: Snapshot) usize { return self.items.len / 32; }
    pub fn item(self: Snapshot, i: usize) ev.Item {
        const bytes = self.items[i*32..][0..32];
        return .{ .object = .{ .bytes = bytes[0..16].* }, .revision = .{ .bytes = bytes[16..32].* } };
    }
};
pub const Tag = struct { namespace: ids.NamespaceId, name: []const u8, target: ev.Target };
pub const Diff = struct { same_object: bool, content_changed: bool, metadata_changed: bool, deleted_before: bool, deleted_after: bool };
pub const SnapshotDiff = struct { added: usize = 0, removed: usize = 0, changed: usize = 0, unchanged: usize = 0 };

/// Names and metadata borrow immutable event allocations. Mutate a staged
/// state or a recovery state only; discard the state after an apply error.
pub const State = struct {
    allocator: A,
    events: std.ArrayList([]u8) = .empty,
    journal_bytes: usize = 0,
    namespaces: std.AutoHashMap(Id, Namespace),
    objects: std.AutoHashMap(Id, Object),
    revisions: std.AutoHashMap(Id, Revision),
    revision_order: std.ArrayList(ids.RevisionId) = .empty,
    snapshots: std.AutoHashMap(Id, Snapshot),
    tags: std.AutoHashMap(Id, Tag),

    pub fn init(a: A) State {
        return .{ .allocator = a, .namespaces = std.AutoHashMap(Id, Namespace).init(a),
            .objects = std.AutoHashMap(Id, Object).init(a), .revisions = std.AutoHashMap(Id, Revision).init(a),
            .snapshots = std.AutoHashMap(Id, Snapshot).init(a), .tags = std.AutoHashMap(Id, Tag).init(a) };
    }
    pub fn deinit(self: *State) void {
        self.namespaces.deinit(); self.objects.deinit(); self.revisions.deinit();
        self.revision_order.deinit(self.allocator); self.snapshots.deinit(); self.tags.deinit();
        for (self.events.items) |event| self.allocator.free(event);
        self.events.deinit(self.allocator);
    }
    pub fn clone(self: *const State) !State {
        var next = init(self.allocator); errdefer next.deinit();
        for (self.events.items) |event| try next.apply(event);
        return next;
    }
    pub fn apply(self: *State, event: []const u8) !void {
        if (event.len == 0 or self.events.items.len >= max_events or event.len > max_journal_bytes - self.journal_bytes -| 4) return error.VersionJournalLimit;
        try self.events.ensureUnusedCapacity(self.allocator, 1);
        const owned = try self.allocator.dupe(u8, event);
        self.events.appendAssumeCapacity(owned);
        self.journal_bytes += owned.len + 4;
        try self.applyOwned(owned);
    }
    fn applyOwned(self: *State, bytes: []const u8) !void {
        var r: ev.Reader = .{ .bytes = bytes };
        const kind = try r.int(u8);
        const ordinal: u64 = self.events.items.len;
        switch (kind) {
            @intFromEnum(ev.Kind.namespace) => {
                const name = try r.name(); try r.end();
                const id = ev.namespaceId(name);
                if (self.namespaces.contains(id.bytes)) return error.NamespaceExists;
                try self.namespaces.put(id.bytes, .{ .id = id, .name = name });
            },
            @intFromEnum(ev.Kind.revision) => {
                const ns: ids.NamespaceId = .{ .bytes = try r.id() };
                if (!self.namespaces.contains(ns.bytes)) return error.NamespaceNotFound;
                const name = try r.name();
                const parent = ev.optionalId(try r.id());
                const blob: ?ids.BlobId = switch (try r.int(u8)) {
                    0 => null, 1 => .{ .sha256 = (try r.take(32))[0..32].* }, else => return error.InvalidVersionEvent,
                };
                const metadata = try r.meta(); try r.end();
                const obj = ev.objectId(ns, name);
                const previous = self.objects.get(obj.bytes);
                if (previous) |p| {
                    if (!std.mem.eql(u8, p.name, name) or !std.mem.eql(u8, &p.namespace.bytes, &ns.bytes)) return error.IdentityCollision;
                    if (!std.mem.eql(u8, &ev.idBytes(p.last), &ev.idBytes(parent))) return error.RevisionConflict;
                    if (blob == null and p.head == null) return error.ObjectNotFound;
                } else if (parent != null or blob == null) return error.ObjectNotFound;
                var seq: [8]u8 = undefined;
                std.mem.writeInt(u64, &seq, ordinal, .little);
                const id: ids.RevisionId = .{ .bytes = ev.identity("revision", &.{ &seq, bytes }) };
                if (self.revisions.contains(id.bytes) or std.mem.eql(u8, &id.bytes, &ev.zero)) return error.IdentityCollision;
                try self.revisions.put(id.bytes, .{ .id = id, .object = obj, .parent = parent, .blob = blob, .metadata = metadata, .ordinal = ordinal });
                try self.revision_order.append(self.allocator, id);
                try self.objects.put(obj.bytes, .{ .id = obj, .namespace = ns, .name = if (previous) |p| p.name else name,
                    .last = id, .head = if (blob != null) id else null });
            },
            @intFromEnum(ev.Kind.snapshot) => {
                const ns: ids.NamespaceId = .{ .bytes = try r.id() };
                if (!self.namespaces.contains(ns.bytes)) return error.NamespaceNotFound;
                const name = try r.name();
                const full = switch (try r.int(u8)) { 0 => false, 1 => true, else => return error.InvalidVersionEvent };
                const metadata = try r.meta();
                const n = try r.int(u32);
                if (n > ev.max_snapshot_items) return error.SnapshotLimit;
                const items = try r.take(@as(usize, n)*32); try r.end();
                const id = ev.snapshotId(ns, name);
                if (self.snapshots.contains(id.bytes)) return error.SnapshotExists;
                const snap: Snapshot = .{ .id = id, .namespace = ns, .name = name, .full = full, .metadata = metadata, .items = items, .ordinal = ordinal };
                var previous: ?Id = null;
                for (0..snap.count()) |i| {
                    const item = snap.item(i);
                    if (previous) |p| { if (std.mem.order(u8, &p, &item.object.bytes) != .lt) return error.InvalidSnapshotItems; }
                    previous = item.object.bytes;
                    const obj = self.objects.get(item.object.bytes) orelse return error.ObjectNotFound;
                    const rev = self.revisions.get(item.revision.bytes) orelse return error.RevisionNotFound;
                    if (!std.mem.eql(u8, &obj.namespace.bytes, &ns.bytes) or !std.mem.eql(u8, &rev.object.bytes, &obj.id.bytes) or rev.blob == null) return error.InvalidSnapshotItems;
                    if (full and !std.mem.eql(u8, &ev.idBytes(obj.head), &rev.id.bytes)) return error.InvalidSnapshotItems;
                }
                if (full) {
                    var it = self.objects.valueIterator();
                    var count: usize = 0;
                    while (it.next()) |obj| { if (std.mem.eql(u8, &obj.namespace.bytes, &ns.bytes) and obj.head != null) count += 1; }
                    if (count != snap.count()) return error.InvalidSnapshotItems;
                }
                try self.snapshots.put(id.bytes, snap);
            },
            @intFromEnum(ev.Kind.restore) => {
                const id = try r.id(); try r.end();
                const snap = self.snapshots.get(id) orelse return error.SnapshotNotFound;
                if (snap.full) {
                    var it = self.objects.valueIterator();
                    while (it.next()) |obj| { if (std.mem.eql(u8, &obj.namespace.bytes, &snap.namespace.bytes)) obj.head = null; }
                }
                for (0..snap.count()) |i| {
                    const item = snap.item(i);
                    const obj = self.objects.getPtr(item.object.bytes) orelse return error.ObjectNotFound;
                    obj.head = item.revision;
                }
            },
            @intFromEnum(ev.Kind.tag), @intFromEnum(ev.Kind.delete_tag) => {
                const ns: ids.NamespaceId = .{ .bytes = try r.id() };
                if (!self.namespaces.contains(ns.bytes)) return error.NamespaceNotFound;
                const name = try r.name();
                const id = ev.tagId(ns, name);
                if (kind == @intFromEnum(ev.Kind.delete_tag)) {
                    try r.end();
                    if (!self.tags.remove(id)) return error.TagNotFound;
                    return;
                }
                const target_kind = try r.int(u8);
                const target_id = try r.id(); try r.end();
                const target: ev.Target = switch (target_kind) {
                    1 => blk: {
                        const rev = self.revisions.get(target_id) orelse return error.RevisionNotFound;
                        const obj = self.objects.get(rev.object.bytes) orelse return error.ObjectNotFound;
                        if (!std.mem.eql(u8, &obj.namespace.bytes, &ns.bytes)) return error.CrossNamespaceReference;
                        break :blk .{ .revision = rev.id };
                    },
                    2 => blk: {
                        const snap = self.snapshots.get(target_id) orelse return error.SnapshotNotFound;
                        if (!std.mem.eql(u8, &snap.namespace.bytes, &ns.bytes)) return error.CrossNamespaceReference;
                        break :blk .{ .snapshot = snap.id };
                    },
                    else => return error.InvalidVersionEvent,
                };
                if (self.tags.get(id)) |old| {
                    if (!std.mem.eql(u8, old.name, name) or !std.mem.eql(u8, &old.namespace.bytes, &ns.bytes)) return error.IdentityCollision;
                }
                try self.tags.put(id, .{ .namespace = ns, .name = name, .target = target });
            },
            else => return error.InvalidVersionEvent,
        }
    }
    pub fn head(self: *const State, ns: ids.NamespaceId, name: []const u8) ?Revision {
        const obj = self.objects.get(ev.objectId(ns, name).bytes) orelse return null;
        return self.revisions.get((obj.head orelse return null).bytes);
    }
    pub fn last(self: *const State, ns: ids.NamespaceId, name: []const u8) ?ids.RevisionId {
        const obj = self.objects.get(ev.objectId(ns, name).bytes) orelse return null;
        return obj.last;
    }
    pub fn history(self: *const State, a: A, object: ids.ObjectId) ![]ids.RevisionId {
        if (!self.objects.contains(object.bytes)) return error.ObjectNotFound;
        var list: std.ArrayList(ids.RevisionId) = .empty; defer list.deinit(a);
        for (self.revision_order.items) |id| {
            const rev = self.revisions.get(id.bytes).?;
            if (std.mem.eql(u8, &rev.object.bytes, &object.bytes)) try list.append(a, id);
        }
        return list.toOwnedSlice(a);
    }
    pub fn capture(self: *const State, a: A, ns: ids.NamespaceId) ![]ev.Item {
        if (!self.namespaces.contains(ns.bytes)) return error.NamespaceNotFound;
        var list: std.ArrayList(ev.Item) = .empty; defer list.deinit(a);
        var it = self.objects.valueIterator();
        while (it.next()) |obj| {
            if (!std.mem.eql(u8, &obj.namespace.bytes, &ns.bytes)) continue;
            if (obj.head) |id| try list.append(a, .{ .object = obj.id, .revision = id });
        }
        std.mem.sort(ev.Item, list.items, {}, ev.itemLess);
        return list.toOwnedSlice(a);
    }
    pub fn resolveTag(self: *const State, ns: ids.NamespaceId, name: []const u8) ?ev.Target {
        const tag = self.tags.get(ev.tagId(ns, name)) orelse return null;
        return tag.target;
    }
    pub fn diff(self: *const State, before: ids.RevisionId, after: ids.RevisionId) !Diff {
        const x = self.revisions.get(before.bytes) orelse return error.RevisionNotFound;
        const y = self.revisions.get(after.bytes) orelse return error.RevisionNotFound;
        return .{ .same_object = std.mem.eql(u8, &x.object.bytes, &y.object.bytes),
            .content_changed = !std.meta.eql(x.blob, y.blob), .metadata_changed = !std.mem.eql(u8, x.metadata, y.metadata),
            .deleted_before = x.blob == null, .deleted_after = y.blob == null };
    }
    pub fn diffSnapshots(self: *const State, before: ids.SnapshotId, after: ids.SnapshotId) !SnapshotDiff {
        const x = self.snapshots.get(before.bytes) orelse return error.SnapshotNotFound;
        const y = self.snapshots.get(after.bytes) orelse return error.SnapshotNotFound;
        if (!std.mem.eql(u8, &x.namespace.bytes, &y.namespace.bytes)) return error.CrossNamespaceReference;
        var i: usize = 0; var j: usize = 0; var result: SnapshotDiff = .{};
        while (i < x.count() and j < y.count()) {
            const left = x.item(i); const right = y.item(j);
            switch (std.mem.order(u8, &left.object.bytes, &right.object.bytes)) {
                .lt => { result.removed += 1; i += 1; },
                .gt => { result.added += 1; j += 1; },
                .eq => {
                    if (std.mem.eql(u8, &left.revision.bytes, &right.revision.bytes)) result.unchanged += 1 else result.changed += 1;
                    i += 1; j += 1;
                },
            }
        }
        result.removed += x.count() - i; result.added += y.count() - j;
        return result;
    }
    pub fn encode(self: *const State) ![]u8 {
        const out = try self.allocator.alloc(u8, 12 + self.journal_bytes + 32);
        @memcpy(out[0..8], "KOVJ\x01\x00\x00\x00");
        std.mem.writeInt(u32, out[8..12], @intCast(self.events.items.len), .little);
        var pos: usize = 12;
        for (self.events.items) |event| {
            std.mem.writeInt(u32, out[pos..][0..4], @intCast(event.len), .little);
            pos += 4; @memcpy(out[pos..][0..event.len], event); pos += event.len;
        }
        std.crypto.hash.sha2.Sha256.hash(out[0..pos], out[pos..][0..32], .{});
        return out;
    }
    pub fn decode(a: A, bytes: []const u8) !State {
        if (bytes.len < 44 or bytes.len > max_journal_bytes + 44 or !std.mem.eql(u8, bytes[0..8], "KOVJ\x01\x00\x00\x00")) return error.InvalidVersionJournal;
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes[0..bytes.len-32], &digest, .{});
        if (!std.mem.eql(u8, &digest, bytes[bytes.len-32..])) return error.InvalidVersionJournal;
        var r: ev.Reader = .{ .bytes = bytes[8..bytes.len-32] };
        const count = try r.int(u32);
        if (count > max_events) return error.VersionJournalLimit;
        var state = init(a); errdefer state.deinit();
        for (0..count) |_| {
            const n = try r.int(u32);
            try state.apply(try r.take(n));
        }
        try r.end();
        return state;
    }
    pub fn applyWal(self: *State, payload: []const u8) !void {
        if (payload.len == 0) return error.InvalidVersionEvent;
        switch (payload[0]) {
            wal_operation => try self.apply(payload[1..]),
            wal_import => {
                if (self.events.items.len != 0) return error.VersionStateNotEmpty;
                const imported = try decode(self.allocator, payload[1..]);
                self.deinit();
                self.* = imported;
            },
            else => {},
        }
    }
};
