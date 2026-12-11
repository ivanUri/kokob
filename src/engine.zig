const std = @import("std");
const Allocator = std.mem.Allocator;

const layout = @import("storage/layout.zig");
const manifest = @import("storage/manifest.zig");
const objects = @import("storage/object_store.zig");
const snapshots = @import("storage/snapshot_store.zig");
const key = @import("core/key.zig");

pub const Engine = struct {
    allocator: Allocator,
    io: std.Io,
    root: []const u8,

    pub fn open(allocator: Allocator, io: std.Io, root: []const u8) !Engine {
        try layout.ensure(allocator, io, root);
        return .{ .allocator = allocator, .io = io, .root = try allocator.dupe(u8, root) };
    }

    pub fn deinit(self: *Engine) void {
        self.allocator.free(self.root);
    }

    pub fn putFile(self: *Engine, logical_key: []const u8, input_path: []const u8) !void {
        if (!key.isSafeName(logical_key)) return error.InvalidKey;
        const data = try std.Io.Dir.cwd().readFileAlloc(self.io, input_path, self.allocator, .limited(objects.max_object_bytes));
        defer self.allocator.free(data);
        const digest = try objects.put(self.allocator, self.io, self.root, data);
        const current = try manifest.read(self.allocator, self.io, self.root, "state/working.manifest");
        defer self.allocator.free(current);
        const updated = try manifest.upsert(self.allocator, current, logical_key, &digest);
        defer self.allocator.free(updated);
        try manifest.write(self.allocator, self.io, self.root, "state/working.manifest", updated);
        std.debug.print("stored {s} ({d} bytes, sha256:{s})\n", .{ logical_key, data.len, &digest });
    }

    pub fn getFile(self: *Engine, logical_key: []const u8, output_path: []const u8) !void {
        const current = try manifest.read(self.allocator, self.io, self.root, "state/working.manifest");
        defer self.allocator.free(current);
        const digest = manifest.find(current, logical_key) orelse return error.KeyNotFound;
        const data = try objects.get(self.allocator, self.io, self.root, digest);
        defer self.allocator.free(data);
        try std.Io.Dir.cwd().writeFile(self.io, .{ .sub_path = output_path, .data = data });
    }

    pub fn snapshot(self: *Engine, name: []const u8) !void {
        try snapshots.create(self.allocator, self.io, self.root, name);
    }

    pub fn restore(self: *Engine, name: []const u8) !void {
        try snapshots.restore(self.allocator, self.io, self.root, name);
    }

    pub fn listSnapshots(self: *Engine) !void {
        try snapshots.list(self.allocator, self.io, self.root);
    }

    pub fn verify(self: *Engine) !usize {
        const current = try manifest.read(self.allocator, self.io, self.root, "state/working.manifest");
        defer self.allocator.free(current);
        var checked: usize = 0;
        var lines = std.mem.splitScalar(u8, current, '\n');
        while (lines.next()) |line| {
            const tab = std.mem.indexOfScalar(u8, line, '\t') orelse continue;
            try objects.verify(self.allocator, self.io, self.root, line[tab + 1 ..]);
            checked += 1;
        }
        return checked;
    }
};
