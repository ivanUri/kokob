const std = @import("std");
const ids = @import("../core/ids.zig");
const key = @import("../core/key.zig");
pub const A = std.mem.Allocator;
pub const Id = [16]u8;
pub const zero: Id = @splat(0);
pub const max_metadata = 64 * 1024;
pub const max_snapshot_items = 65536;
pub const Kind = enum(u8) { namespace = 1, revision = 2, snapshot = 3, restore = 4, tag = 5, delete_tag = 6, pin = 7, unpin = 8 };
pub const Item = struct { object: ids.ObjectId, revision: ids.RevisionId };
pub const Target = union(enum) { revision: ids.RevisionId, snapshot: ids.SnapshotId };

pub fn identity(domain: []const u8, parts: []const []const u8) Id {
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    h.update("KokoB/P2/v1/");
    h.update(domain);
    for (parts) |part| {
        var len: [8]u8 = undefined;
        std.mem.writeInt(u64, &len, part.len, .little);
        h.update(&len);
        h.update(part);
    }
    var digest: [32]u8 = undefined;
    h.final(&digest);
    return digest[0..16].*;
}
pub fn namespaceId(name: []const u8) ids.NamespaceId { return .{ .bytes = identity("namespace", &.{name}) }; }
pub fn objectId(ns: ids.NamespaceId, name: []const u8) ids.ObjectId { return .{ .bytes = identity("object", &.{ &ns.bytes, name }) }; }
pub fn snapshotId(ns: ids.NamespaceId, name: []const u8) ids.SnapshotId { return .{ .bytes = identity("snapshot", &.{ &ns.bytes, name }) }; }
pub fn tagId(ns: ids.NamespaceId, name: []const u8) Id { return identity("tag", &.{ &ns.bytes, name }); }
pub fn validName(name: []const u8) !void { if (!key.isSafeName(name)) return error.InvalidVersionName; }
pub fn validMetadata(meta: []const u8) !void { if (meta.len > max_metadata) return error.MetadataTooLarge; }
pub fn optionalId(id: Id) ?ids.RevisionId { return if (std.mem.eql(u8, &id, &zero)) null else .{ .bytes = id }; }
pub fn idBytes(id: ?ids.RevisionId) Id { return if (id) |v| v.bytes else zero; }
pub fn itemLess(_: void, a: Item, b: Item) bool { return std.mem.order(u8, &a.object.bytes, &b.object.bytes) == .lt; }

pub const Reader = struct {
    bytes: []const u8, pos: usize = 0,
    pub fn take(self: *Reader, n: usize) ![]const u8 {
        if (n > self.bytes.len - self.pos) return error.InvalidVersionEvent;
        const out = self.bytes[self.pos..][0..n];
        self.pos += n;
        return out;
    }
    pub fn int(self: *Reader, comptime T: type) !T {
        const bytes = try self.take(@sizeOf(T));
        return std.mem.readInt(T, bytes[0..@sizeOf(T)], .little);
    }
    pub fn name(self: *Reader) ![]const u8 {
        const len = try self.int(u16);
        const value = try self.take(len);
        try validName(value);
        return value;
    }
    pub fn meta(self: *Reader) ![]const u8 {
        const len = try self.int(u32);
        if (len > max_metadata) return error.MetadataTooLarge;
        return self.take(len);
    }
    pub fn id(self: *Reader) !Id { return (try self.take(16))[0..16].*; }
    pub fn end(self: *Reader) !void { if (self.pos != self.bytes.len) return error.InvalidVersionEvent; }
};
const Builder = struct {
    a: A, data: std.ArrayList(u8) = .empty,
    fn init(a: A, kind: Kind) !Builder {
        var b: Builder = .{ .a = a };
        errdefer b.data.deinit(a);
        try b.data.append(a, @intFromEnum(kind));
        return b;
    }
    fn deinit(self: *Builder) void { self.data.deinit(self.a); }
    fn bytes(self: *Builder, value: []const u8) !void { try self.data.appendSlice(self.a, value); }
    fn int(self: *Builder, comptime T: type, value: T) !void {
        var buf: [@sizeOf(T)]u8 = undefined;
        std.mem.writeInt(T, &buf, value, .little);
        try self.bytes(&buf);
    }
    fn name(self: *Builder, value: []const u8) !void {
        try validName(value);
        try self.int(u16, @intCast(value.len));
        try self.bytes(value);
    }
    fn meta(self: *Builder, value: []const u8) !void {
        try validMetadata(value);
        try self.int(u32, @intCast(value.len));
        try self.bytes(value);
    }
    fn finish(self: *Builder) ![]u8 { return self.data.toOwnedSlice(self.a); }
};
pub fn namespaceEvent(a: A, name: []const u8) ![]u8 {
    var b = try Builder.init(a, .namespace); defer b.deinit();
    try b.name(name);
    return b.finish();
}
pub fn revisionEvent(a: A, ns: ids.NamespaceId, name: []const u8, parent: ?ids.RevisionId, blob: ?ids.BlobId, metadata: []const u8) ![]u8 {
    var b = try Builder.init(a, .revision); defer b.deinit();
    try b.bytes(&ns.bytes); try b.name(name); try b.bytes(&idBytes(parent));
    try b.int(u8, if (blob != null) 1 else 0);
    if (blob) |value| try b.bytes(&value.sha256);
    try b.meta(metadata);
    return b.finish();
}
pub fn snapshotEvent(a: A, ns: ids.NamespaceId, name: []const u8, full: bool, items: []const Item, metadata: []const u8) ![]u8 {
    if (items.len > max_snapshot_items) return error.SnapshotLimit;
    const sorted = try a.dupe(Item, items); defer a.free(sorted);
    std.mem.sort(Item, sorted, {}, itemLess);
    var b = try Builder.init(a, .snapshot); defer b.deinit();
    try b.bytes(&ns.bytes); try b.name(name); try b.int(u8, if (full) 1 else 0);
    try b.meta(metadata); try b.int(u32, @intCast(items.len));
    for (sorted) |item| { try b.bytes(&item.object.bytes); try b.bytes(&item.revision.bytes); }
    return b.finish();
}
pub fn restoreEvent(a: A, id: ids.SnapshotId) ![]u8 {
    var b = try Builder.init(a, .restore); defer b.deinit();
    try b.bytes(&id.bytes); return b.finish();
}
pub fn tagEvent(a: A, ns: ids.NamespaceId, name: []const u8, target: ?Target) ![]u8 {
    var b = try Builder.init(a, if (target != null) .tag else .delete_tag); defer b.deinit();
    try b.bytes(&ns.bytes); try b.name(name);
    if (target) |t| switch (t) {
        .revision => |v| { try b.int(u8, 1); try b.bytes(&v.bytes); },
        .snapshot => |v| { try b.int(u8, 2); try b.bytes(&v.bytes); },
    };
    return b.finish();
}

/// Global content pin. A pin protects a logical BlobId independently of a revision.
pub fn pinEvent(a: A, blob: ids.BlobId, retain: bool) ![]u8 {
    var b = try Builder.init(a, if (retain) .pin else .unpin); defer b.deinit();
    try b.bytes(&blob.sha256);
    return b.finish();
}
