const std = @import("std");

pub const max_bytes: usize = 64 * 1024;
pub const Phase = enum { started, before_captured, command_finished, after_captured, completed };
pub const Record = struct {
    version: u32 = 1,
    token: []const u8,
    store: []const u8,
    workspace: []const u8,
    before: []const u8,
    after: []const u8,
    phase: Phase,
    exit_code: ?i32 = null,
};

fn validate(record: Record) !void {
    if (record.version != 1 or record.token.len == 0 or record.token.len > 180 or
        record.store.len == 0 or record.workspace.len == 0 or record.before.len == 0 or record.after.len == 0) return error.InvalidSessionRecord;
    if (record.store.len + record.workspace.len + record.before.len + record.after.len > max_bytes) return error.SessionRecordTooLarge;
}

/// Each update is a complete JSON record written, synced and atomically
/// replaced. The last durable phase is therefore enough to classify an
/// interrupted session without guessing that a child or checkpoint finished.
pub fn publish(a: std.mem.Allocator, io: std.Io, path: []const u8, record: Record) !void {
    try validate(record);
    const bytes = try std.json.Stringify.valueAlloc(a, record, .{});
    defer a.free(bytes);
    if (bytes.len > max_bytes) return error.SessionRecordTooLarge;
    const atomic = try std.Io.Dir.cwd().createFileAtomic(io, path, .{ .replace = true });
    var file = atomic;
    defer file.deinit(io);
    try file.file.writePositionalAll(io, bytes, 0);
    try file.file.sync(io);
    try file.replace(io);
}

pub fn load(a: std.mem.Allocator, io: std.Io, path: []const u8) !std.json.Parsed(Record) {
    const file = try std.Io.Dir.cwd().openFile(io, path, .{ .allow_directory = false, .follow_symlinks = false });
    defer file.close(io);
    const size = (try file.stat(io)).size;
    if (size > max_bytes) return error.SessionRecordTooLarge;
    const bytes = try a.alloc(u8, @intCast(size));
    defer a.free(bytes);
    if (try file.readPositionalAll(io, bytes, 0) != bytes.len) return error.InvalidSessionRecord;
    const parsed = try std.json.parseFromSlice(Record, a, bytes, .{ .allocate = .alloc_always, .ignore_unknown_fields = false });
    errdefer parsed.deinit();
    try validate(parsed.value);
    return parsed;
}

test "session journal roundtrip is bounded" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/session.json", .{tmp.sub_path});
    defer a.free(path);
    const record: Record = .{ .token = "t", .store = "/store", .workspace = "/workspace", .before = "before", .after = "after", .phase = .before_captured };
    try publish(a, std.testing.io, path, record);
    const loaded = try load(a, std.testing.io, path);
    defer loaded.deinit();
    try std.testing.expectEqual(Phase.before_captured, loaded.value.phase);
}
