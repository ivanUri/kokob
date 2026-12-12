const std=@import("std");
const inspector=@import("../storage/format_inspector.zig");
pub fn run(init:std.process.Init,args:anytype)!void{
    if(args.len<3)return error.InvalidArguments;
    const a=init.gpa;
    const bytes=if(std.mem.eql(u8,args[2],"capabilities") and args.len==3)
        try std.json.Stringify.valueAlloc(a,inspector.capabilities,.{})
    else if(std.mem.eql(u8,args[2],"inspect") and args.len==4)
        try std.json.Stringify.valueAlloc(a,try inspector.inspectFile(a,init.io,args[3]),.{})
    else if(std.mem.eql(u8,args[2],"bundle") and args.len==4)
        try std.json.Stringify.valueAlloc(a,try inspector.inspectBundle(a,init.io,args[3]),.{})
    else return error.InvalidArguments;
    defer a.free(bytes);
    try std.Io.File.stdout().writeStreamingAll(init.io,bytes);
    try std.Io.File.stdout().writeStreamingAll(init.io,"\n");
}
