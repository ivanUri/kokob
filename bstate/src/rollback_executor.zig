const std = @import("std");
const tx = @import("rollback_transaction.zig");
const journal = @import("rollback_journal.zig");

/// Backend must hold exclusive workspace ownership, verify both trees,
/// implement no-replace same-filesystem renames and sync affected parents.
/// On any failure stop; never attempt an implicit compensating rename.
pub fn execute(a: std.mem.Allocator, io: std.Io, directory: []const u8, record: tx.Record, backend: anytype) !void {
    var state = record;
    try state.validate();
    if (state.phase != .prepared) return error.InvalidTransition;
    try backend.preflight(state);
    try journal.publish(a, io, directory, state);
    try backend.syncJournal(directory);
    try state.advance(.moving_original);
    try journal.publish(a, io, directory, state);
    try backend.syncJournal(directory);
    try backend.saveOriginal(state);
    try backend.syncParents(state);
    try state.advance(.original_saved);
    try journal.publish(a, io, directory, state);
    try backend.syncJournal(directory);
    try state.advance(.installing_target);
    try journal.publish(a, io, directory, state);
    try backend.syncJournal(directory);
    try backend.installTarget(state);
    try backend.syncParents(state);
    try backend.verifyTarget(state);
    try state.advance(.completed);
    try journal.publish(a, io, directory, state);
    try backend.syncJournal(directory);
}

fn persistNext(a: std.mem.Allocator, io: std.Io, directory: []const u8, state: *tx.Record, phase: tx.Phase, backend: anytype) !void {
    try state.advance(phase);
    try journal.publish(a, io, directory, state.*);
    try backend.syncJournal(directory);
}

/// Caller holds the same exclusive lock as execute and supplies a decision
/// derived from the complete journal chain and verified filesystem evidence.
pub fn resumeTransaction(a: std.mem.Allocator, io: std.Io, directory: []const u8, record: tx.Record, decision: @import("rollback_reconcile.zig").Decision, backend: anytype) !void {
    var state = record;
    try state.validate();
    if (decision == .conflict) return error.RecoveryConflict;
    try backend.syncJournal(directory);
    if (decision == .not_started) {
        try backend.preflight(state);
        if (state.phase == .prepared) try persistNext(a, io, directory, &state, .moving_original, backend);
        if (state.phase != .moving_original) return error.InvalidTransition;
        try backend.saveOriginal(state);
    }
    if (decision == .not_started or decision == .original_saved) {
        try backend.syncParents(state);
        if (state.phase == .moving_original) try persistNext(a, io, directory, &state, .original_saved, backend);
        if (state.phase == .original_saved) try persistNext(a, io, directory, &state, .installing_target, backend);
        if (state.phase != .installing_target) return error.InvalidTransition;
        try backend.installTarget(state);
    }
    try backend.syncParents(state);
    try backend.verifyTarget(state);
    if (state.phase == .installing_target) try persistNext(a, io, directory, &state, .completed, backend);
    if (state.phase != .completed) return error.InvalidTransition;
}
