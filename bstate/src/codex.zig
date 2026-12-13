const std = @import("std");
const session = @import("session.zig");

pub fn main(init: std.process.Init) !void {
    const input = try init.minimal.args.toSlice(init.arena.allocator());
    var args: std.ArrayList([]const u8) = .empty;
    defer args.deinit(init.gpa);
    try args.append(init.gpa, input[0]);
    var split: usize = 1;
    while (split < input.len and !std.mem.eql(u8, input[split], "--")) {
        if (std.mem.eql(u8, input[split], "--codex-bin")) {
            if (split + 1 >= input.len) return error.InvalidArguments;
            split += 2;
        } else {
            try args.append(init.gpa, input[split]);
            split += 1;
        }
    }
    if (split >= input.len) return error.InvalidArguments;
    const codex_bin = blk: {
        var value: []const u8 = "codex";
        var i: usize = 1;
        while (i + 1 < split) : (i += 1) {
            if (std.mem.eql(u8, input[i], "--codex-bin")) value = input[i + 1];
        }
        break :blk value;
    };
    try args.append(init.gpa, "--");
    try args.append(init.gpa, codex_bin);
    try args.appendSlice(init.gpa, input[split + 1 ..]);
    const code = try session.run(init, args.items);
    if (code != 0) std.process.exit(code);
}
