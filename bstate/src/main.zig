const std = @import("std");
const runtime = @import("runtime.zig");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 3) return error.InvalidArguments;
    const capture = args.len == 5 and std.mem.eql(u8, args[1], "capture-staged");
    const verify = args.len == 6 and std.mem.eql(u8, args[1], "verify-revision");
    const export_revision = args.len == 7 and std.mem.eql(u8, args[1], "export-revision");
    if (!capture and !verify and !export_revision) return error.InvalidArguments;
    var rt = try runtime.Runtime.open(init.gpa, init.io, args[2]);
    defer rt.close();
    if (verify) return rt.verifyRevision(init.gpa, args[3], args[4], args[5]);
    if (export_revision) return rt.exportVerified(init.gpa, args[3], args[4], args[5], args[6]);
    const revision = try rt.capture(args[3], args[4]);
    const hex = std.fmt.bytesToHex(revision.bytes, .lower);
    try std.Io.File.stdout().writeStreamingAll(init.io, &hex);
    try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
}
