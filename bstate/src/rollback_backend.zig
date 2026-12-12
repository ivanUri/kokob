const std = @import("std");
const tx = @import("rollback_transaction.zig");
const runtime = @import("runtime.zig");
const rollback = @import("rollback.zig");
const loader = @import("state_load.zig");
extern fn bstate_rb_sync_file([*:0]const u8) c_int;
extern fn bstate_rb_rename([*:0]const u8, [*:0]const u8) c_int;
extern fn bstate_rb_sync([*:0]const u8) c_int;
extern fn bstate_rb_lock([*:0]const u8) c_int;
extern fn bstate_rb_unlock(c_int) void;

pub const Backend = struct {
    a: std.mem.Allocator,
    io: std.Io,
    rt: *runtime.Runtime,

    pub fn lock(self: Backend, path: []const u8) !c_int {
        const z = try self.a.dupeZ(u8, path);
        defer self.a.free(z);
        const fd = bstate_rb_lock(z);
        if (fd < 0) return error.LockFailed;
        return fd;
    }
    pub fn unlock(_: Backend, fd: c_int) void { bstate_rb_unlock(fd); }
    pub fn syncJournal(self: Backend, path: []const u8) !void {
        const z = try self.a.dupeZ(u8, path);
        defer self.a.free(z);
        if (bstate_rb_sync(z) != 0) return error.DirectorySyncFailed;
    }
    fn rename(self: Backend, from: []const u8, to: []const u8) !void {
        const f = try self.a.dupeZ(u8, from);
        defer self.a.free(f);
        const t = try self.a.dupeZ(u8, to);
        defer self.a.free(t);
        if (bstate_rb_rename(f, t) != 0) return error.RenameFailed;
    }
    fn syncTree(self: Backend, path: []const u8, depth: usize) !void {
        if (depth > 64) return error.TreeTooDeep;
        var dir = try std.Io.Dir.cwd().openDir(self.io, path, .{ .iterate = true, .follow_symlinks = false });
        defer dir.close(self.io);
        var it = dir.iterate();
        while (try it.next(self.io)) |entry| {
            const child = try std.fs.path.join(self.a, &.{path, entry.name});
            defer self.a.free(child);
            switch (entry.kind) {
                .directory => try self.syncTree(child, depth + 1),
                .file => {
                    const z = try self.a.dupeZ(u8, child);
                    defer self.a.free(z);
                    if (bstate_rb_sync_file(z) != 0) return error.FileSyncFailed;
                },
                else => return error.UnsupportedFileType,
            }
        }
        try self.syncJournal(path);
    }
    pub fn preflight(self: Backend, state: tx.Record) !void {
        const before = try loader.load(self.a, self.rt, state.expected);
        defer before.deinit();
        const after = try loader.load(self.a, self.rt, state.target);
        defer after.deinit();
        try rollback.verifyWorkspace(self.a, self.io, state.workspace, before.value);
        try rollback.verifyWorkspace(self.a, self.io, state.replacement, after.value);
        try self.syncTree(state.replacement, 0);
        try self.syncTree(state.workspace, 0);
        try self.syncParents(state);
    }
    pub fn saveOriginal(self: Backend, state: tx.Record) !void { try self.rename(state.workspace, state.original); }
    pub fn installTarget(self: Backend, state: tx.Record) !void { try self.rename(state.replacement, state.workspace); }
    pub fn syncParents(self: Backend, state: tx.Record) !void {
        for ([_][]const u8{state.workspace, state.original, state.replacement}) |path| {
            try self.syncJournal(std.fs.path.dirname(path) orelse return error.InvalidRoot);
        }
    }
    pub fn verifyTarget(self: Backend, state: tx.Record) !void {
        const after = try loader.load(self.a, self.rt, state.target);
        defer after.deinit();
        try rollback.verifyWorkspace(self.a, self.io, state.workspace, after.value);
    }
};

pub fn inspect(backend: Backend, state: tx.Record) !@import("rollback_reconcile.zig").Decision {
    const before = try loader.load(backend.a, backend.rt, state.expected);
    defer before.deinit();
    const after = try loader.load(backend.a, backend.rt, state.target);
    defer after.deinit();
    return @import("rollback_reconcile.zig").decide(state.phase,
        try classifyTree(backend, state.workspace, before.value, after.value),
        try classifyTree(backend, state.original, before.value, after.value),
        try classifyTree(backend, state.replacement, before.value, after.value));
}

fn classifyTree(backend: Backend, path: []const u8, before: @import("manifest.zig").Manifest, after: @import("manifest.zig").Manifest) !@import("rollback_reconcile.zig").Tree {
    var dir = std.Io.Dir.cwd().openDir(backend.io, path, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return .absent,
        else => return err,
    };
    dir.close(backend.io);
    return switch (try @import("recovery_state.zig").classify(backend.a, backend.io, path, before, after)) {
        .unchanged => .expected,
        .target_present => .target,
        .ambiguous => .both,
        .conflict => .unknown,
    };
}
