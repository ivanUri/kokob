const std = @import("std");
const kokob = @import("kokob");

pub fn main(init: std.process.Init) !void {
    const a = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 3) return error.InvalidArguments;
    const mode = args[1];
    const write = std.mem.eql(u8, mode, "ingest");
    var store = if (write) try kokob.Store.open(a, init.io, args[2], .{ .checkpoint_every_transactions = 0, .reuse_wal_handle = true }) else try kokob.Store.openReadOnly(a, init.io, args[2], .{});
    defer store.close();
    if (write) {
        if (args.len < 5 or (args.len-3)%2 != 0) return error.InvalidArguments;
        const ns = try store.namespace("benchmark");
        const files = try a.alloc(kokob.RevisionFile, (args.len-3)/2); defer a.free(files);
        for (files, 0..) |*file, i| file.* = .{ .key = args[3+i*2], .path = args[4+i*2] };
        const revisions = try store.putRevisionBatch(ns, files, true); defer store.freeHistory(revisions);
        _ = try store.snapshot(ns, "baseline", null, "");
        try store.checkpoint();
    } else if (std.mem.eql(u8, mode, "export")) {
        if (args.len < 5 or (args.len-3)%2 != 0) return error.InvalidArguments;
        const files = try a.alloc(kokob.RevisionExport, (args.len-3)/2); defer a.free(files);
        for (files, 0..) |*file, i| {
            var rev = try store.getHead(kokob.Store.namespaceId("benchmark"), args[3+i*2]); defer rev.deinit(a);
            file.* = .{ .id = rev.id, .path = args[4+i*2] };
        }
        try store.exportRevisionBatch(files);
    } else if (!std.mem.eql(u8, mode, "reopen") and !std.mem.eql(u8, mode, "plan")) return error.InvalidArguments;
    const estimate = if (std.mem.eql(u8, mode, "plan")) try store.estimatePackConsolidation() else null;
    const json = try std.json.Stringify.valueAlloc(a, .{ .runtime = store.stats(), .wal = store.walIoStats(), .cache = store.cacheStats(), .consolidation = estimate }, .{}); defer a.free(json);
    try std.Io.File.stdout().writeStreamingAll(init.io, json);
    try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
}
