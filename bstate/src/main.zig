const std = @import("std");
const runtime = @import("runtime.zig");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 5 or !std.mem.eql(u8, args[1], "capture-staged")) return error.InvalidArguments;
    var rt = try runtime.Runtime.open(init.gpa, init.io, args[2]);
    defer rt.close();
    const revision = try rt.capture(args[3], args[4]);
    const hex = std.fmt.bytesToHex(revision.bytes, .lower);
    try std.Io.File.stdout().writeStreamingAll(init.io, &hex);
    try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
}
