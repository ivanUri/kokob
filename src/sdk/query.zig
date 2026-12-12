//! Owned SDK query results; no returned slice borrows version event storage.
const std = @import("std");
const ids = @import("../core/ids.zig");
const ev = @import("../storage/version_event.zig");
const v = @import("../storage/version_state.zig");
const A = std.mem.Allocator;
pub const max_page_size = 1024;
pub const Id = [16]u8;
pub const Cursor = struct { scope: [32]u8, after: Id };
pub const Request = struct { limit: usize = 100, cursor: ?Cursor = null };
pub const Name = struct {
    bytes: [180]u8 = @splat(0), len: u8 = 0,
    pub fn init(name: []const u8) Name {
        var result: Name = .{};
        result.len = @intCast(name.len);
        @memcpy(result.bytes[0..name.len], name);
        return result;
    }
    pub fn slice(self: *const Name) []const u8 { return self.bytes[0..self.len]; }
};
pub const Namespace = struct { id: ids.NamespaceId, name: Name };
pub const Object = struct { id: ids.ObjectId, namespace: ids.NamespaceId, name: Name, head: ?ids.RevisionId, last: ?ids.RevisionId };
pub const Snapshot = struct { id: ids.SnapshotId, namespace: ids.NamespaceId, name: Name, full: bool, count: usize, ordinal: u64 };
pub const Tag = struct { id: Id, namespace: ids.NamespaceId, name: Name, target: ev.Target };
pub const Revision = struct { id: ids.RevisionId, object: ids.ObjectId, parent: ?ids.RevisionId, blob: ?ids.BlobId, ordinal: u64, metadata: []u8,
    pub fn deinit(self: *Revision, a: A) void { a.free(self.metadata); self.* = undefined; }
};
pub fn Page(comptime T: type) type {
    return struct {
        items: []T, next: ?Cursor,
        pub fn deinit(self: *@This(), a: A) void { a.free(self.items); self.* = undefined; }
    };
}
fn scope(state: *const v.State, domain: []const u8, filter: []const u8) ![32]u8 {
    // Fingerprint full immutable event prefix, including restore and tag edits.
    // Cursor is bound to a query and state; no persisted cursor or hidden index.
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    h.update("KokoB/query/v1/");
    var len:[8]u8=undefined;
    for ([_][]const u8{domain,filter}) |part| {
        std.mem.writeInt(u64,&len,part.len,.little);h.update(&len);h.update(part);
    }
    for(state.events.items)|event|{
        std.mem.writeInt(u64,&len,event.len,.little);h.update(&len);h.update(event);
    }
    var digest: [32]u8 = undefined; h.final(&digest); return digest;
}
fn validate(req: Request, fingerprint: [32]u8) !void {
    if (req.limit == 0 or req.limit > max_page_size) return error.InvalidPageLimit;
    if (req.cursor) |cursor| if (!std.mem.eql(u8, &cursor.scope, &fingerprint)) return error.StaleCursor;
}
fn after(req: Request, id: Id) bool {
    return if (req.cursor) |cursor| std.mem.order(u8, &id, &cursor.after) == .gt else true;
}
fn getId(comptime T: type, row: T) Id {
    if (T == ev.Item) return row.object.bytes;
    if (T == Tag) return row.id;
    return row.id.bytes;
}
fn finish(comptime T: type, a: A, list: []T, req: Request, fingerprint: [32]u8) !Page(T) {
    const Sort = struct { fn less(_: void, x: T, y: T) bool { return std.mem.order(u8, &getId(T,x), &getId(T,y)) == .lt; } };
    std.mem.sort(T, list, {}, Sort.less);
    const n = @min(req.limit, list.len);
    return .{ .items = try a.dupe(T,list[0..n]), .next = if (list.len > n) .{ .scope = fingerprint, .after = getId(T,list[n-1]) } else null };
}
fn requireNs(state: *const v.State, ns: ids.NamespaceId) !void {
    if (!state.namespaces.contains(ns.bytes)) return error.NamespaceNotFound;
}
pub fn namespaces(state: *const v.State, a: A, req: Request) !Page(Namespace) {
    const fp = try scope(state,"namespaces",""); try validate(req,fp);
    var rows: std.ArrayList(Namespace) = .empty; defer rows.deinit(a);
    var it = state.namespaces.valueIterator();
    while (it.next()) |x| if (after(req,x.id.bytes)) { try rows.append(a,.{ .id=x.id,.name=Name.init(x.name) }); };
    return finish(Namespace,a,rows.items,req,fp);
}
pub fn objects(state: *const v.State,a: A,ns: ids.NamespaceId,req: Request) !Page(Object) {
    try requireNs(state,ns);
    const fp = try scope(state,"objects",&ns.bytes); try validate(req,fp);
    var rows: std.ArrayList(Object) = .empty; defer rows.deinit(a);
    var it = state.objects.valueIterator();
    while (it.next()) |x| if (std.meta.eql(x.namespace,ns) and after(req,x.id.bytes)) {
        try rows.append(a,.{.id=x.id,.namespace=x.namespace,.name=Name.init(x.name),.head=x.head,.last=x.last});
    };
    return finish(Object,a,rows.items,req,fp);
}
pub fn snapshots(state: *const v.State,a: A,ns: ids.NamespaceId,req: Request) !Page(Snapshot) {
    try requireNs(state,ns);
    const fp = try scope(state,"snapshots",&ns.bytes); try validate(req,fp);
    var rows: std.ArrayList(Snapshot) = .empty; defer rows.deinit(a);
    var it = state.snapshots.valueIterator();
    while (it.next()) |x| if (std.meta.eql(x.namespace,ns) and after(req,x.id.bytes)) {
        try rows.append(a,.{.id=x.id,.namespace=x.namespace,.name=Name.init(x.name),.full=x.full,.count=x.count(),.ordinal=x.ordinal});
    };
    return finish(Snapshot,a,rows.items,req,fp);
}
pub fn tags(state: *const v.State,a: A,ns: ids.NamespaceId,req: Request) !Page(Tag) {
    try requireNs(state,ns);
    const fp = try scope(state,"tags",&ns.bytes); try validate(req,fp);
    var rows: std.ArrayList(Tag) = .empty; defer rows.deinit(a);
    var it = state.tags.iterator();
    while (it.next()) |x| if (std.meta.eql(x.value_ptr.namespace,ns) and after(req,x.key_ptr.*)) {
        try rows.append(a,.{.id=x.key_ptr.*,.namespace=ns,.name=Name.init(x.value_ptr.name),.target=x.value_ptr.target});
    };
    return finish(Tag,a,rows.items,req,fp);
}
pub fn members(state: *const v.State,a: A,id: ids.SnapshotId,req: Request) !Page(ev.Item) {
    const snap = state.snapshots.get(id.bytes) orelse return error.SnapshotNotFound;
    const fp = try scope(state,"members",&id.bytes); try validate(req,fp);
    var rows: std.ArrayList(ev.Item) = .empty; defer rows.deinit(a);
    for (0..snap.count()) |i| {
        const item = snap.item(i);
        if (after(req,item.object.bytes)) try rows.append(a,item);
    }
    return finish(ev.Item,a,rows.items,req,fp);
}
pub fn revision(state: *const v.State,a: A,id: ids.RevisionId) !Revision {
    const x = state.revisions.get(id.bytes) orelse return error.RevisionNotFound;
    return .{.id=x.id,.object=x.object,.parent=x.parent,.blob=x.blob,.ordinal=x.ordinal,.metadata=try a.dupe(u8,x.metadata)};
}
pub fn head(state: *const v.State,a: A,ns: ids.NamespaceId,name: []const u8) !Revision {
    const x = state.head(ns,name) orelse return error.ObjectNotFound;
    return revision(state,a,x.id);
}
pub fn snapshotMetadata(state: *const v.State,a: A,id: ids.SnapshotId) ![]u8 {
    const x = state.snapshots.get(id.bytes) orelse return error.SnapshotNotFound;
    return a.dupe(u8,x.metadata);
}
test "bounded pagination and cursor scope" {
    const a=std.testing.allocator;
    var state=v.State.init(a); defer state.deinit();
    for ([_][]const u8{"a","b","c"}) |name| {
        const event=try ev.namespaceEvent(a,name); defer a.free(event); try state.apply(event);
    }
    var first=try namespaces(&state,a,.{.limit=2}); defer first.deinit(a);
    var second=try namespaces(&state,a,.{.limit=2,.cursor=first.next}); defer second.deinit(a);
    try std.testing.expectEqual(@as(usize,2),first.items.len);
    try std.testing.expectEqual(@as(usize,1),second.items.len);
    try std.testing.expect(second.next==null);
    try std.testing.expectError(error.InvalidPageLimit,namespaces(&state,a,.{.limit=0}));
    const event=try ev.namespaceEvent(a,"d"); defer a.free(event); try state.apply(event);
    try std.testing.expectError(error.StaleCursor,namespaces(&state,a,.{.cursor=first.next}));
}

pub const HistoryCursor=struct{scope:[32]u8,after_ordinal:u64};
pub const HistoryRequest=struct{limit:usize=100,cursor:?HistoryCursor=null};
pub const HistoryRow=struct{id:ids.RevisionId,object:ids.ObjectId,parent:?ids.RevisionId,blob:?ids.BlobId,ordinal:u64};
pub const HistoryPage=struct{
    items:[]HistoryRow,next:?HistoryCursor,
    pub fn deinit(self:*HistoryPage,a:A)void{a.free(self.items);self.*=undefined;}
};
/// Chronological committed revision history. Metadata is fetched separately.
pub fn history(state:*const v.State,a:A,object:ids.ObjectId,req:HistoryRequest)!HistoryPage{
    if(!state.objects.contains(object.bytes))return error.ObjectNotFound;
    if(req.limit==0 or req.limit>max_page_size)return error.InvalidPageLimit;
    const fingerprint=try scope(state,"history",&object.bytes);
    if(req.cursor)|cursor|if(!std.mem.eql(u8,&cursor.scope,&fingerprint))return error.StaleCursor;
    var rows:std.ArrayList(HistoryRow)=.empty;defer rows.deinit(a);
    var more=false;
    for(state.revision_order.items)|id|{
        const rev=state.revisions.get(id.bytes) orelse return error.InvalidVersionJournal;
        if(!std.meta.eql(rev.object,object))continue;
        if(req.cursor)|cursor|if(rev.ordinal<=cursor.after_ordinal)continue;
        if(rows.items.len==req.limit){more=true;break;}
        try rows.append(a,.{.id=rev.id,.object=rev.object,.parent=rev.parent,.blob=rev.blob,.ordinal=rev.ordinal});
    }
    const next:?HistoryCursor=if(more).{.scope=fingerprint,.after_ordinal=rows.items[rows.items.len-1].ordinal} else null;
    return .{.items=try rows.toOwnedSlice(a),.next=next};
}
pub fn getObject(state:*const v.State,id:ids.ObjectId)!Object{
    const row=state.objects.get(id.bytes) orelse return error.ObjectNotFound;
    return .{.id=row.id,.namespace=row.namespace,.name=Name.init(row.name),.head=row.head,.last=row.last};
}
pub fn getSnapshot(state:*const v.State,id:ids.SnapshotId)!Snapshot{
    const row=state.snapshots.get(id.bytes) orelse return error.SnapshotNotFound;
    return .{.id=row.id,.namespace=row.namespace,.name=Name.init(row.name),.full=row.full,.count=row.count(),.ordinal=row.ordinal};
}
