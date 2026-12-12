const std = @import("std");

pub const Kind = enum { write, truncate, unlink, rename_overwrite, metadata };
pub const Phase = enum { initial, captured, prepared, applied, durable, completed, uncertain };

/// Single operation state machine. The backend must serialize conflicting
/// handles and namespace operations. No mutation before durable intent.
pub const Operation = struct {
    kind: Kind,
    phase: Phase = .initial,

    pub fn advance(self: *Operation, next: Phase) !void {
        const allowed = switch (self.phase) {
            .initial => next == .captured,
            .captured => next == .prepared,
            .prepared => next == .applied or next == .uncertain,
            .applied => next == .durable or next == .uncertain,
            .durable => next == .completed or next == .uncertain,
            .completed, .uncertain => false,
        };
        if (!allowed) return error.InvalidTransition;
        self.phase = next;
    }

    pub fn mayMutate(self: Operation) bool {
        return self.phase == .prepared;
    }
};

test "mutation requires captured revision and durable intent" {
    var op: Operation = .{ .kind = .truncate };
    try std.testing.expect(!op.mayMutate());
    try std.testing.expectError(error.InvalidTransition, op.advance(.applied));
    try op.advance(.captured);
    try op.advance(.prepared);
    try std.testing.expect(op.mayMutate());
    try op.advance(.applied);
    try op.advance(.durable);
    try op.advance(.completed);
    try std.testing.expect(!op.mayMutate());
}

test "uncertain operation cannot be replayed blindly" {
    var op: Operation = .{ .kind = .write };
    try op.advance(.captured);
    try op.advance(.prepared);
    try op.advance(.uncertain);
    try std.testing.expectError(error.InvalidTransition, op.advance(.applied));
}
