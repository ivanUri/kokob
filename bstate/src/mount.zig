const std = @import("std");
extern fn bstate_mount_ro(backing: [*:0]const u8, mountpoint: [*:0]const u8) c_int;

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 3) return error.InvalidArguments;
    // Require canonical, disjoint paths supplied by the operator.
    const backing = try a.dupeZ(u8, args[1]);
    const mountpoint = try a.dupeZ(u8, args[2]);
    if (std.mem.eql(u8, backing, mountpoint)) return error.InvalidArguments;
    if (bstate_mount_ro(backing.ptr, mountpoint.ptr) != 0) return error.MountFailed;
}
