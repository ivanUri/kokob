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
    // Only a staged projection borrows the old immutable event prefix.
    borrowed_prefix: usize = 0,
    namespaces: std.AutoHashMap(Id, Namespace),
    objects: std.AutoHashMap(Id, Object),
    revisions: std.AutoHashMap(Id, Revision),
    revision_order: std.ArrayList(ids.RevisionId) = .empty,
    snapshots: std.AutoHashMap(Id, Snapshot),
    tags: std.AutoHashMap(Id, Tag),
    pins: std.AutoHashMap([32]u8, void),

    pub fn init(a: A) State {
        return .{ .allocator = a, .namespaces = std.AutoHashMap(Id, Namespace).init(a),
            .objects = std.AutoHashMap(Id, Object).init(a), .revisions = std.AutoHashMap(Id, Revision).init(a),
            .snapshots = std.AutoHashMap(Id, Snapshot).init(a), .tags = std.AutoHashMap(Id, Tag).init(a), .pins = std.AutoHashMap([32]u8, void).init(a) };
    }
    pub fn deinit(self: *State) void {
        self.namespaces.deinit(); self.objects.deinit(); self.revisions.deinit();
        self.revision_order.deinit(self.allocator); self.snapshots.deinit(); self.tags.deinit(); self.pins.deinit();
        for (self.events.items[self.borrowed_prefix..]) |event| self.allocator.free(event);
        self.events.deinit(self.allocator);
    }
    pub fn clone(self: *const State) !State {
        var next = init(self.allocator); errdefer next.deinit();
        for (self.events.items) |event| try next.apply(event);
        return next;
    }
    /// Stage the projection without reparsing or duplicating immutable event
    /// bytes. Maps are still copied; the old state must outlive this stage.
    pub fn stage(self: *const State) !State {
        if (self.borrowed_prefix != 0) return error.NestedVersionStage;
        var next = init(self.allocator); errdefer next.deinit();
        try next.events.appendSlice(self.allocator, self.events.items);
        next.borrowed_prefix = self.events.items.len;
        next.journal_bytes = self.journal_bytes;
        next.namespaces = try self.namespaces.clone();
        next.objects = try self.objects.clone();
        next.revisions = try self.revisions.clone();
        next.snapshots = try self.snapshots.clone();
        next.tags = try self.tags.clone();
        next.pins = try self.pins.clone();
        try next.revision_order.appendSlice(self.allocator, self.revision_order.items);
        return next;
    }

    /// No allocation after durable WAL commit. Move ownership of the event
    /// prefix into the new projection, then discard the old maps.
    pub fn adopt(self: *State, old: *State) void {
        std.debug.assert(old.borrowed_prefix == 0);
        std.debug.assert(self.borrowed_prefix == old.events.items.len);
        old.events.items.len = 0;
        self.borrowed_prefix = 0;
        old.deinit();
        old.* = self.*;
        self.* = undefined;
    }

    pub fn apply(self: *State, event: []const u8) !void {
        if (event.len == 0 or self.events.items.len >= max_events or event.len > (max_journal_bytes - self.journal_bytes) -| 4) return error.VersionJournalLimit;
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
            @intFromEnum(ev.Kind.pin), @intFromEnum(ev.Kind.unpin) => {
                const digest = (try r.take(32))[0..32].*;
                try r.end();
                if (kind == @intFromEnum(ev.Kind.pin)) {
                    if (self.pins.contains(digest)) return error.PinExists;
                    try self.pins.put(digest, {});
                } else if (!self.pins.remove(digest)) return error.PinNotFound;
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
        const obj = self.objects.get(object.bytes) orelse return error.ObjectNotFound;
        var list: std.ArrayList(ids.RevisionId) = .empty; defer list.deinit(a);
        var cursor = obj.last;
        while (cursor) |id| {
            if (list.items.len >= self.revisions.count()) return error.InvalidVersionJournal;
            const rev = self.revisions.get(id.bytes) orelse return error.InvalidVersionJournal;
            if (!std.mem.eql(u8, &rev.object.bytes, &object.bytes)) return error.InvalidVersionJournal;
            try list.append(a, id);
            cursor = rev.parent;
        }
        std.mem.reverse(ids.RevisionId, list.items);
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
    /// Check both immutable journal and materialized indexes. Comparing only
    /// journal bytes would miss a damaged in-memory projection.
    pub fn equivalent(self: *const State, other: *const State) bool {
        if (self.namespaces.count() != other.namespaces.count() or self.objects.count() != other.objects.count() or
            self.revisions.count() != other.revisions.count() or self.snapshots.count() != other.snapshots.count() or
            self.tags.count() != other.tags.count() or self.pins.count() != other.pins.count() or self.events.items.len != other.events.items.len or
            self.journal_bytes != other.journal_bytes or self.revision_order.items.len != other.revision_order.items.len) return false;
        for (self.events.items, other.events.items) |x, y| if (!std.mem.eql(u8, x, y)) return false;
        for (self.revision_order.items, other.revision_order.items) |x, y| if (!std.mem.eql(u8, &x.bytes, &y.bytes)) return false;
        var namespaces_it = self.namespaces.iterator();
        while (namespaces_it.next()) |entry| {
            const x = entry.value_ptr.*;
            const y = other.namespaces.get(entry.key_ptr.*) orelse return false;
            if (!std.meta.eql(x.id, y.id) or !std.mem.eql(u8, x.name, y.name)) return false;
        }
        var objects_it = self.objects.iterator();
        while (objects_it.next()) |entry| {
            const x = entry.value_ptr.*;
            const y = other.objects.get(entry.key_ptr.*) orelse return false;
            if (!std.meta.eql(x.id, y.id) or !std.meta.eql(x.namespace, y.namespace) or !std.meta.eql(x.head, y.head) or
                !std.meta.eql(x.last, y.last) or !std.mem.eql(u8, x.name, y.name)) return false;
        }
        var revisions_it = self.revisions.iterator();
        while (revisions_it.next()) |entry| {
            const x = entry.value_ptr.*;
            const y = other.revisions.get(entry.key_ptr.*) orelse return false;
            if (!std.meta.eql(x.id, y.id) or !std.meta.eql(x.object, y.object) or !std.meta.eql(x.parent, y.parent) or
                !std.meta.eql(x.blob, y.blob) or x.ordinal != y.ordinal or !std.mem.eql(u8, x.metadata, y.metadata)) return false;
        }
        var snapshots_it = self.snapshots.iterator();
        while (snapshots_it.next()) |entry| {
            const x = entry.value_ptr.*;
            const y = other.snapshots.get(entry.key_ptr.*) orelse return false;
            if (!std.meta.eql(x.id, y.id) or !std.meta.eql(x.namespace, y.namespace) or x.full != y.full or x.ordinal != y.ordinal or
                !std.mem.eql(u8, x.name, y.name) or !std.mem.eql(u8, x.metadata, y.metadata) or !std.mem.eql(u8, x.items, y.items)) return false;
        }
        var tags_it = self.tags.iterator();
        while (tags_it.next()) |entry| {
            const x = entry.value_ptr.*;
            const y = other.tags.get(entry.key_ptr.*) orelse return false;
            if (!std.meta.eql(x.namespace, y.namespace) or !std.meta.eql(x.target, y.target) or !std.mem.eql(u8, x.name, y.name)) return false;
        }
        var pin_it = self.pins.keyIterator();
        while (pin_it.next()) |digest| if (!other.pins.contains(digest.*)) return false;
        return true;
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

test "namespace isolation, explicit snapshot overlays, tags and stable journal" {
    const a = std.testing.allocator;
    var state = State.init(a); defer state.deinit();
    const ns = ev.namespaceId("demo");
    const other = ev.namespaceId("other");
    const ns_event = try ev.namespaceEvent(a, "demo"); defer a.free(ns_event);
    try state.apply(ns_event);
    const other_event = try ev.namespaceEvent(a, "other"); defer a.free(other_event);
    try state.apply(other_event);
    const first = try ev.revisionEvent(a, ns, "item", null, .{ .sha256 = @splat(1) }, "meta1"); defer a.free(first);
    try state.apply(first);
    const rev1 = state.head(ns, "item").?;
    const other_first = try ev.revisionEvent(a, other, "item", null, .{ .sha256 = @splat(1) }, ""); defer a.free(other_first);
    try state.apply(other_first);
    try std.testing.expect(!std.mem.eql(u8, &rev1.object.bytes, &state.head(other, "item").?.object.bytes));
    const second = try ev.revisionEvent(a, ns, "item", rev1.id, .{ .sha256 = @splat(2) }, "meta2"); defer a.free(second);
    try state.apply(second);
    const rev2 = state.head(ns, "item").?;
    const additional = try ev.revisionEvent(a, ns, "extra", null, .{ .sha256 = @splat(3) }, ""); defer a.free(additional);
    try state.apply(additional);
    const items = try state.capture(a, ns); defer a.free(items);
    const full = try ev.snapshotEvent(a, ns, "full", true, items, ""); defer a.free(full);
    try state.apply(full);
    const snap = try ev.snapshotEvent(a, ns, "selected", false, &.{.{ .object = rev1.object, .revision = rev1.id }}, ""); defer a.free(snap);
    try state.apply(snap);
    const diff = try state.diffSnapshots(ev.snapshotId(ns, "full"), ev.snapshotId(ns, "selected"));
    try std.testing.expectEqual(@as(usize, 1), diff.changed);
    try std.testing.expectEqual(@as(usize, 1), diff.removed);
    const restore = try ev.restoreEvent(a, ev.snapshotId(ns, "selected")); defer a.free(restore);
    try state.apply(restore);
    try std.testing.expectEqual(rev1.id, state.head(ns, "item").?.id);
    try std.testing.expect(state.head(ns, "extra") != null);
    try std.testing.expectEqual(rev2.id, state.last(ns, "item").?);
    const tag = try ev.tagEvent(a, ns, "release", .{ .revision = rev1.id }); defer a.free(tag);
    try state.apply(tag);
    const moved = try ev.tagEvent(a, ns, "release", .{ .snapshot = ev.snapshotId(ns, "full") }); defer a.free(moved);
    try state.apply(moved);
    try std.testing.expectEqual(ev.snapshotId(ns, "full"), state.resolveTag(ns, "release").?.snapshot);
    const untag = try ev.tagEvent(a, ns, "release", null); defer a.free(untag);
    try state.apply(untag);
    try std.testing.expect(state.resolveTag(ns, "release") == null);
    const encoded = try state.encode(); defer a.free(encoded);
    var reopened = try State.decode(a, encoded); defer reopened.deinit();
    const encoded_again = try reopened.encode(); defer a.free(encoded_again);
    try std.testing.expectEqualSlices(u8, encoded, encoded_again);
    const history_ids = try reopened.history(a, rev1.object); defer a.free(history_ids);
    try std.testing.expectEqual(@as(usize, 2), history_ids.len);
    try std.testing.expect((try reopened.diff(history_ids[0], history_ids[1])).content_changed);
    encoded[12] ^= 1;
    try std.testing.expectError(error.InvalidVersionJournal, State.decode(a, encoded));
}

test "version staging borrows event prefix and adopts ownership only on commit" {
    const a = std.testing.allocator;
    var state = State.init(a); defer state.deinit();
    const event = try ev.namespaceEvent(a, "base"); defer a.free(event);
    try state.apply(event);
    const next_event = try ev.namespaceEvent(a, "next"); defer a.free(next_event);
    {
        var staged = try state.stage(); defer staged.deinit();
        try std.testing.expect(staged.events.items[0].ptr == state.events.items[0].ptr);
        try staged.apply(next_event);
        try std.testing.expectEqual(@as(usize, 1), state.namespaces.count());
    }
    {
        var staged = try state.stage();
        errdefer staged.deinit();
        try staged.apply(next_event);
        staged.adopt(&state);
    }
    try std.testing.expectEqual(@as(usize, 2), state.namespaces.count());
    try std.testing.expectEqual(@as(usize, 0), state.borrowed_prefix);
    const encoded = try state.encode(); defer a.free(encoded);
    var replayed = try State.decode(a, encoded); defer replayed.deinit();
    try std.testing.expect(state.equivalent(&replayed));
}
