//! Read-only detailed changes; no restore or mutation takes place.
const std=@import("std");
const v=@import("../storage/version_state.zig");
const ids=@import("../core/ids.zig");
const A=std.mem.Allocator;
pub const Change=struct { object:ids.ObjectId, before:?ids.RevisionId, after:?ids.RevisionId };
pub const max_changes=131072;
fn less(_:void,x:Change,y:Change) bool {return std.mem.order(u8,&x.object.bytes,&y.object.bytes)==.lt;}
fn append(a:A,out:*std.ArrayList(Change),object:ids.ObjectId,before:?ids.RevisionId,after:?ids.RevisionId)!void {
    if(std.meta.eql(before,after))return;
    if(out.items.len>=max_changes)return error.ChangeLimit;
    try out.append(a,.{.object=object,.before=before,.after=after});
}
pub fn compare(state:*const v.State,a:A,before:ids.SnapshotId,after:ids.SnapshotId)![]Change{
    const x=state.snapshots.get(before.bytes) orelse return error.SnapshotNotFound;
    const y=state.snapshots.get(after.bytes) orelse return error.SnapshotNotFound;
    if(!std.meta.eql(x.namespace,y.namespace))return error.CrossNamespaceReference;
    var out:std.ArrayList(Change)=.empty; defer out.deinit(a);
    var i:usize=0; var j:usize=0;
    while(i<x.count() or j<y.count()){
        if(i==x.count()){const r=y.item(j);try append(a,&out,r.object,null,r.revision);j+=1;continue;}
        if(j==y.count()){const l=x.item(i);try append(a,&out,l.object,l.revision,null);i+=1;continue;}
        const l=x.item(i);const r=y.item(j);
        switch(std.mem.order(u8,&l.object.bytes,&r.object.bytes)){
            .lt=>{try append(a,&out,l.object,l.revision,null);i+=1;},
            .gt=>{try append(a,&out,r.object,null,r.revision);j+=1;},
            .eq=>{try append(a,&out,l.object,l.revision,r.revision);i+=1;j+=1;},
        }
    }
    return out.toOwnedSlice(a);
}
pub fn preview(state:*const v.State,a:A,id:ids.SnapshotId)![]Change{
    const snap=state.snapshots.get(id.bytes) orelse return error.SnapshotNotFound;
    var out:std.ArrayList(Change)=.empty;defer out.deinit(a);
    var selected=std.AutoHashMap([16]u8,void).init(a);defer selected.deinit();
    for(0..snap.count())|i|{
        const item=snap.item(i);
        const obj=state.objects.get(item.object.bytes) orelse return error.ObjectNotFound;
        try selected.put(item.object.bytes,{});
        try append(a,&out,obj.id,obj.head,item.revision);
    }
    if(snap.full){
        var it=state.objects.valueIterator();
        while(it.next())|obj|if(std.meta.eql(obj.namespace,snap.namespace) and !selected.contains(obj.id.bytes)){
            try append(a,&out,obj.id,obj.head,null);
        };
    }
    std.mem.sort(Change,out.items,{},less);
    return out.toOwnedSlice(a);
}
test "full restore preview clears unlisted heads, selected overlay does not"{
    const a=std.testing.allocator;const ev=@import("../storage/version_event.zig");
    var state=v.State.init(a);defer state.deinit();
    const ns=ev.namespaceId("demo");
    const ne=try ev.namespaceEvent(a,"demo");defer a.free(ne);try state.apply(ne);
    const re=try ev.revisionEvent(a,ns,"a",null,.{.sha256=@splat(1)},"");defer a.free(re);try state.apply(re);
    const items=try state.capture(a,ns);defer a.free(items);
    const full=try ev.snapshotEvent(a,ns,"full",true,items,"");defer a.free(full);try state.apply(full);
    const partial=try ev.snapshotEvent(a,ns,"partial",false,items,"");defer a.free(partial);try state.apply(partial);
    const added=try ev.revisionEvent(a,ns,"b",null,.{.sha256=@splat(2)},"");defer a.free(added);try state.apply(added);
    const x=try preview(&state,a,ev.snapshotId(ns,"full"));defer a.free(x);
    const y=try preview(&state,a,ev.snapshotId(ns,"partial"));defer a.free(y);
    try std.testing.expectEqual(@as(usize,1),x.len);
    try std.testing.expect(x[0].after==null);
    try std.testing.expectEqual(@as(usize,0),y.len);
    try std.testing.expect(state.head(ns,"b")!=null);
}
