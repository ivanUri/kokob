const std = @import("std");
const dispatcher = @import("dispatcher.zig");

extern "c" fn openat(c_int, [*:0]const u8, c_int, ...) c_int;
extern "c" fn write(c_int, [*]const u8, usize) isize;
extern "c" fn fsync(c_int) c_int;
extern "c" fn close(c_int) c_int;
extern "c" fn renameat(c_int, [*:0]const u8, c_int, [*:0]const u8) c_int;

// Linux flags. Journal directory must be pinned, private, and exclusively owned.
const create_flags: c_int = 1 | 64 | 128 | 0x20000 | 0x80000;

pub const Record = struct {
    version: u32 = 1,
    id: []const u8,
    path: []const u8,
    kind: dispatcher.Kind,
    revision: []const u8,
    before_sha256: []const u8,
    phase: dispatcher.Phase,
};

/// Publish a complete record via exclusive staging, file fsync, rename and
/// directory fsync. Caller supplies unique staging name and serialized writer.
pub fn publish(a: std.mem.Allocator, dir: c_int, record: Record, stage: [:0]const u8, final: [:0]const u8) !void {
    try validateName(stage);
    try validateName(final);
    if (std.mem.eql(u8, stage, final)) return error.InvalidJournalName;
    const bytes = try std.json.Stringify.valueAlloc(a, record, .{});
    defer a.free(bytes);
    if (bytes.len > 65536) return error.JournalRecordTooLarge;
    const fd = openat(dir, stage.ptr, create_flags, @as(c_uint, 0o600));
    if (fd < 0) return error.JournalOpenFailed;
    var opened = true;
    defer if (opened) { _ = close(fd); };
    var offset: usize = 0;
    while (offset < bytes.len) {
        const n = write(fd, bytes[offset..].ptr, bytes.len - offset);
        if (n <= 0) return error.JournalWriteFailed;
        offset += @intCast(n);
    }
    if (fsync(fd) != 0) return error.JournalSyncFailed;
    opened = false;
    if (close(fd) != 0) return error.JournalCloseFailed;
    if (renameat(dir, stage.ptr, dir, final.ptr) != 0) return error.JournalRenameFailed;
    if (fsync(dir) != 0) return error.JournalDirectorySyncFailed;
}

fn validateName(name: []const u8) !void {
    if (name.len == 0 or name.len > 180 or std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return error.InvalidJournalName;
    for (name) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_' and c != '.') return error.InvalidJournalName;
}

test "journal names are single safe components" {
    try validateName("operation-123.json");
    try std.testing.expectError(error.InvalidJournalName, validateName("../escape"));
}
