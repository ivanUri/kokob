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
