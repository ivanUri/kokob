const std = @import("std");
const runtime = @import("runtime.zig");
const bridge = @import("mount_runtime.zig");
extern fn bstate_validate_layout(backing: [*:0]const u8, mountpoint: [*:0]const u8, store: ?[*:0]const u8, journal: ?[*:0]const u8) c_int;
extern fn bstate_mount_ro(backing: [*:0]const u8, mountpoint: [*:0]const u8) c_int;
extern fn bstate_mount_experimental(backing: [*:0]const u8, mountpoint: [*:0]const u8, journal: [*:0]const u8, ctx: *bridge.Context) c_int;
extern fn bstate_verify_journal(ctx: *bridge.Context, fd: c_int) c_int;
extern fn bstate_open_journal(path: [*:0]const u8) c_int;
extern "c" fn close(c_int) c_int;

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    if (args.len != 3 and args.len != 5) return error.InvalidArguments;
    const backing = try a.dupeZ(u8, args[1]);
    const mountpoint = try a.dupeZ(u8, args[2]);
    if (std.mem.eql(u8, backing, mountpoint)) return error.InvalidArguments;
    if (args.len == 3) {
        if (bstate_validate_layout(backing.ptr, mountpoint.ptr, null, null) != 0) return error.InvalidLayout;
        if (bstate_mount_ro(backing.ptr, mountpoint.ptr) != 0) return error.MountFailed;
        return;
    }
    const journal = try a.dupeZ(u8, args[4]);
    const store = try a.dupeZ(u8, args[3]);
    if (bstate_validate_layout(backing.ptr, mountpoint.ptr, store.ptr, journal.ptr) != 0) return error.InvalidLayout;
    const fd = bstate_open_journal(journal.ptr);
    if (fd < 0) return error.JournalOpenFailed;
    defer _ = close(fd);
    var ctx: bridge.Context = .{
        .allocator = init.gpa,
        .rt = try runtime.Runtime.open(init.gpa, init.io, args[3]),
        .journal_fd = fd,
    };
    defer ctx.rt.close();
    if (bstate_verify_journal(&ctx, fd) != 0) return error.JournalRequiresRecovery;
    if (bstate_mount_experimental(backing.ptr, mountpoint.ptr, journal.ptr, &ctx) != 0) return error.MountFailed;
}
