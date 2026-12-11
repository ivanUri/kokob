const std = @import("std");
const builtin = @import("builtin");
const options = @import("build_options");
extern "c" fn getenv([*:0]const u8) ?[*:0]const u8;
extern "c" fn raise(c_int) c_int;

pub fn hit(name: []const u8) void {
    if (comptime options.crash_hooks and builtin.os.tag == .linux) {
        const selected = getenv("KOKOB_CRASH_BOUNDARY") orelse return;
        if (!std.mem.eql(u8, std.mem.span(selected), name)) return;
        std.debug.print("KOKOB_BOUNDARY:{s}\n", .{name});
        _ = raise(19); // Linux SIGSTOP; parent must SIGKILL.
    }
}
