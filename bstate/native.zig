const std = @import("std");
const kokob = @import("kokob");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 4 or (args.len - 2) % 2 != 0) return error.InvalidArguments;
    var store = try kokob.Store.open(init.gpa, init.io, args[1], .{});
    defer store.close();
    const ns = try store.namespace("bstate");
    var i: usize = 2;
    while (i < args.len) : (i += 2) {
        const rev = try store.putRevision(ns, args[i], args[i+1], "", true);
        const hex = std.fmt.bytesToHex(rev.bytes, .lower);
        try std.Io.File.stdout().writeStreamingAll(init.io, &hex);
        try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
    }
}
