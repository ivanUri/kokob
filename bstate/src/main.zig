const std = @import("std");
const runtime = @import("runtime.zig");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 3) return error.InvalidArguments;
    const capture = args.len == 5 and std.mem.eql(u8, args[1], "capture-staged");
    const verify = args.len == 6 and std.mem.eql(u8, args[1], "verify-revision");
    const export_revision = args.len == 7 and std.mem.eql(u8, args[1], "export-revision");
    const history = args.len == 4 and std.mem.eql(u8, args[1], "history");
    const head = args.len == 4 and std.mem.eql(u8, args[1], "head");
    if (!capture and !verify and !export_revision and !history and !head) return error.InvalidArguments;
    var rt = try runtime.Runtime.open(init.gpa, init.io, args[2]);
    defer rt.close();
    if (history) {
        const revisions = try rt.history(args[3]);
        defer rt.freeHistory(revisions);
        for (revisions) |id| {
            const hex = std.fmt.bytesToHex(id.bytes, .lower);
            try std.Io.File.stdout().writeStreamingAll(init.io, &hex);
            try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
        }
        return;
    }
    if (head) {
        var revision = try rt.head(args[3]);
        defer revision.deinit(init.gpa);
        const hex = std.fmt.bytesToHex(revision.id.bytes, .lower);
        try std.Io.File.stdout().writeStreamingAll(init.io, &hex);
        try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
        return;
    }
    if (verify) return rt.verifyRevision(init.gpa, args[3], args[4], args[5]);
    if (export_revision) return rt.exportVerified(init.gpa, args[3], args[4], args[5], args[6]);
    const revision = try rt.capture(args[3], args[4]);
    const hex = std.fmt.bytesToHex(revision.bytes, .lower);
    try std.Io.File.stdout().writeStreamingAll(init.io, &hex);
    try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
}
