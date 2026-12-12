const std = @import("std");
const tx = @import("rollback_transaction.zig");
pub const max_bytes = 65536;

/// Each phase has its own immutable record; caller must sync the containing
/// directory before performing the next filesystem mutation.
pub fn publish(a: std.mem.Allocator, io: std.Io, directory: []const u8, record: tx.Record) !void {
    try record.validate();
    const bytes = try std.json.Stringify.valueAlloc(a, record, .{});
    defer a.free(bytes);
    if (bytes.len > max_bytes) return error.JournalTooLarge;
    const path = try std.fmt.allocPrint(a, "{s}/{s}.json", .{directory, @tagName(record.phase)});
    defer a.free(path);
    var atomic = try std.Io.Dir.cwd().createFileAtomic(io, path, .{ .replace = false });
    defer atomic.deinit(io);
    try atomic.file.writePositionalAll(io, bytes, 0);
    try atomic.file.sync(io);
    try atomic.link(io);
}

pub fn load(a: std.mem.Allocator, io: std.Io, path: []const u8) !std.json.Parsed(tx.Record) {
    const file = try std.Io.Dir.cwd().openFile(io, path, .{ .allow_directory = false, .follow_symlinks = false });
    defer file.close(io);
    const size = (try file.stat(io)).size;
    if (size > max_bytes) return error.JournalTooLarge;
    const bytes = try a.alloc(u8, @intCast(size));
    defer a.free(bytes);
    if (try file.readPositionalAll(io, bytes, 0) != bytes.len) return error.InvalidRecord;
    const parsed = try std.json.parseFromSlice(tx.Record, a, bytes, .{ .allocate = .alloc_always });
    errdefer parsed.deinit();
    try parsed.value.validate();
    return parsed;
}

fn sameIdentity(a: tx.Record, b: tx.Record) bool {
    return a.version == b.version and std.mem.eql(u8, a.workspace, b.workspace) and
        std.mem.eql(u8, a.original, b.original) and std.mem.eql(u8, a.replacement, b.replacement) and
        std.mem.eql(u8, a.expected, b.expected) and std.mem.eql(u8, a.target, b.target);
}

pub fn latest(a: std.mem.Allocator, io: std.Io, directory: []const u8) !std.json.Parsed(tx.Record) {
    var result: ?std.json.Parsed(tx.Record) = null;
    errdefer if (result) |p| p.deinit();
    var gap = false;
    for (std.meta.tags(tx.Phase)) |phase| {
        const path = try std.fmt.allocPrint(a, "{s}/{s}.json", .{directory, @tagName(phase)});
        defer a.free(path);
        const parsed = load(a, io, path) catch |err| switch (err) {
            error.FileNotFound => { gap = true; continue; },
            else => return err,
        };
        if (gap or parsed.value.phase != phase or (result != null and !sameIdentity(result.?.value, parsed.value))) {
            parsed.deinit();
            return error.InvalidJournalChain;
        }
        if (result) |old| old.deinit();
        result = parsed;
    }
    return result orelse error.MissingJournal;
}
