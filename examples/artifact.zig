//! Domain-neutral artifact/dataset example. Explicit source paths only.
//! Each file maps to a stable logical key; one batch publishes references.
const std=@import("std");
const kokob=@import("kokob");
pub fn main(init:std.process.Init)!void{
    const a=init.gpa;
    const args=try init.minimal.args.toSlice(init.arena.allocator());
    if(args.len<4 or args.len%2!=0 or (args.len-2)/2>4096)return error.InvalidArguments;
    const n=(args.len-2)/2;
    const keys=try a.alloc([69]u8,n);defer a.free(keys);
    const files=try a.alloc(kokob.BatchFile,n);defer a.free(files);
    for(files,0..)|*file,i|{
        keys[i]=try kokob.tree_manifest.keyForPath(args[2+i*2]);
        file.*=.{.key=&keys[i],.path=args[3+i*2]};
    }
    var store=try kokob.Store.open(a,init.io,args[1],.{});
    defer store.close();
    try store.putBatch(files,true);
}
