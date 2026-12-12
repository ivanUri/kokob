const std = @import("std");
const kokob = @import("kokob");
pub fn main(init: std.process.Init) !void {
    const a = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 4) return error.InvalidArguments;
    {
        var store = try kokob.Store.open(a, init.io, args[1], .{ .checkpoint_every_transactions = 16, .reuse_wal_handle = true });
        defer store.close();
        try store.put("example", args[2], true);
        try store.checkpoint();
    }
    var reader = try kokob.Store.openReadOnly(a, init.io, args[1], .{ .read_cache_bytes = 8*1024*1024 });
    defer reader.close();
    try reader.get("example", args[3]);
}
