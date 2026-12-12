const std = @import("std");
const tx = @import("rollback_transaction.zig");
pub const Tree = enum { absent, expected, target, both, unknown };
pub const Decision = enum { not_started, original_saved, target_installed, conflict };

fn old(t: Tree) bool { return t == .expected or t == .both; }
fn new(t: Tree) bool { return t == .target or t == .both; }

pub fn decide(phase: tx.Phase, live: Tree, original: Tree, replacement: Tree) Decision {
    if (old(live) and original == .absent and new(replacement) and
        (phase == .prepared or phase == .moving_original)) return .not_started;
    if (live == .absent and old(original) and new(replacement) and
        (phase == .moving_original or phase == .original_saved or phase == .installing_target)) return .original_saved;
    if (new(live) and old(original) and replacement == .absent and
        (phase == .installing_target or phase == .completed)) return .target_installed;
    return .conflict;
}

test "recovery rejects impossible completed state" {
    try std.testing.expectEqual(Decision.conflict, decide(.completed, .expected, .absent, .target));
    try std.testing.expectEqual(Decision.original_saved, decide(.moving_original, .absent, .expected, .target));
    try std.testing.expectEqual(Decision.target_installed, decide(.installing_target, .target, .expected, .absent));
}
