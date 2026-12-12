const std = @import("std");
pub const Phase = enum { prepared, moving_original, original_saved, installing_target, completed };
pub const Record = struct {
    version: u32 = 1,
    workspace: []const u8,
    original: []const u8,
    replacement: []const u8,
    expected: []const u8,
    target: []const u8,
    phase: Phase = .prepared,

    pub fn validate(self: Record) !void {
        if (self.version != 1 or self.expected.len == 0 or self.target.len == 0) return error.InvalidRecord;
        try @import("filesystem.zig").validateLayout(self.workspace, self.original, self.replacement);
    }
    pub fn advance(self: *Record, next: Phase) !void {
        if (@intFromEnum(next) != @intFromEnum(self.phase) + 1) return error.InvalidTransition;
        self.phase = next;
    }
};

test "rollback cannot skip intent phases" {
    var record: Record = .{ .workspace = "/live", .original = "/original", .replacement = "/target", .expected = "before", .target = "after" };
    try record.validate();
    try std.testing.expectError(error.InvalidTransition, record.advance(.completed));
    try record.advance(.moving_original);
    try record.advance(.original_saved);
    try record.advance(.installing_target);
    try record.advance(.completed);
}
