const std = @import("std");
const kokob = @import("kokob");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 4 or (args.len - 2) % 2 != 0 or (args.len - 2) / 2 > 65535) return error.InvalidArguments;
    const files = try init.arena.allocator().alloc(kokob.RevisionFile, (args.len - 2) / 2);
    for (files, 0..) |*file, i| {
        file.* = .{ .key = args[2 + i * 2], .path = args[3 + i * 2] };
    }
    var store = try kokob.Store.open(init.gpa, init.io, args[1], .{});
    defer store.close();
    const ns = store.namespace("bstate") catch |err| switch (err) {
        error.NamespaceExists => kokob.Store.namespaceId("bstate"),
        else => return err,
    };
    const revisions = try store.putRevisionBatch(ns, files, true);
    defer store.freeHistory(revisions);
    for (revisions) |rev| {
        const hex = std.fmt.bytesToHex(rev.bytes, .lower);
        try std.Io.File.stdout().writeStreamingAll(init.io, &hex);
        try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
    }
}
