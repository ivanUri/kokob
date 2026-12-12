const std = @import("std");
const kokob = @import("kokob");

fn number(comptime T: type, value: []const u8) !T {
    return std.fmt.parseInt(T, value, 10) catch error.InvalidArguments;
}

fn writeJson(init: std.process.Init, value: anytype) !void {
    const bytes = try std.json.Stringify.valueAlloc(init.gpa, value, .{});
    defer init.gpa.free(bytes);
    try std.Io.File.stdout().writeStreamingAll(init.io, bytes);
    try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 5) return error.InvalidArguments;
    const root = args[1];
    const payload = args[2];
    const object_count = try number(usize, args[3]);
    const batch_size = try number(usize, args[4]);
    if (object_count == 0 or batch_size == 0 or batch_size > 4096) return error.InvalidArguments;

    var store = try kokob.Store.open(init.gpa, init.io, root, .{
        .checkpoint_every_transactions = 0,
        .reuse_wal_handle = true,
    });
    defer store.close();

    const width = @min(object_count, batch_size);
    const files = try init.gpa.alloc(kokob.BatchFile, width);
    defer init.gpa.free(files);
    const keys = try init.gpa.alloc([]u8, width);
    defer init.gpa.free(keys);

    var offset: usize = 0;
    while (offset < object_count) {
        const count = @min(width, object_count - offset);
        for (0..count) |index| {
            keys[index] = try std.fmt.allocPrint(init.gpa, "metadata-{d}", .{offset + index});
            files[index] = .{ .key = keys[index], .path = payload };
        }
        try store.putBatch(files[0..count], false);
        for (0..count) |index| init.gpa.free(keys[index]);
        offset += count;
    }

    try writeJson(init, .{
        .objects = object_count,
        .batch_size = batch_size,
        .runtime = store.stats(),
        .wal = store.walIoStats(),
    });
}
