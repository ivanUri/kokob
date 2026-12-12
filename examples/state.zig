//! Example application, not a new engine feature. Preserve immutable
//! versions and preview rollback without modifying a working filesystem.
const std=@import("std");
const kokob=@import("kokob");
pub fn main(init:std.process.Init)!void{
    const a=init.gpa;
    const args=try init.minimal.args.toSlice(init.arena.allocator());
    // Use a new example store, two explicitly supplied source files.
    if(args.len!=4)return error.InvalidArguments;
    var store=try kokob.Store.open(a,init.io,args[1],.{});
    defer store.close();
    const ns=try store.namespace("agent-example");
    const object="document";
    _=try store.putRevision(ns,object,args[2],"before",true);
    const baseline=try store.snapshot(ns,"baseline",null,"before edit");
    _=try store.putRevision(ns,object,args[3],"after",true);
    const preview=try store.previewRestore(baseline);defer store.freeChanges(preview);
    const output=try std.json.Stringify.valueAlloc(a,preview,.{});defer a.free(output);
    try std.Io.File.stdout().writeStreamingAll(init.io,output);
    try std.Io.File.stdout().writeStreamingAll(init.io,"\n");
    // No automatic restore or export to source paths.
}
