const std = @import("std");
const Allocator = std.mem.Allocator;

const layout = @import("storage/layout.zig");
const manifest = @import("storage/manifest.zig");
const objects = @import("storage/object_store.zig");
const snapshots = @import("storage/snapshot_store.zig");
const key = @import("core/key.zig");
const backend_mod = @import("storage/backend.zig");
const log_mod = @import("storage/log_store.zig");
const checkpoint_image = @import("storage/checkpoint_image.zig");
const Log = log_mod.LogStore(backend_mod.FileSystem, log_mod.segment_limit);

const state_operation: u8 = 1;
const snapshot_operation: u8 = 2;
const put_operation: u8 = 3;
const max_state_bytes: usize = 60 * 1024 * 1024;

pub const Engine = struct {
    allocator: Allocator,
    io: std.Io,
    root: []const u8,
    log: Log,
    state: []u8,
    read_only: bool = false,

    pub fn open(allocator: Allocator, io: std.Io, root: []const u8) !Engine {
        return openMode(allocator, io, root, false);
    }

    /// Opens a stable read-only view. Multiple readers may coexist; a writer
    /// cannot acquire the store lock until every reader closes.
    pub fn openReadOnly(allocator: Allocator, io: std.Io, root: []const u8) !Engine {
        return openMode(allocator, io, root, true);
    }

    fn openMode(allocator: Allocator, io: std.Io, root: []const u8, read_only: bool) !Engine {
        if (!read_only) try layout.ensure(allocator, io, root);
        var log = if (read_only)
            try Log.initReadOnly(allocator, .{ .allocator = allocator, .io = io }, root)
        else
            try Log.init(allocator, .{ .allocator = allocator, .io = io }, root);
        errdefer log.deinit();
        var self = Engine{
            .allocator = allocator,
            .io = io,
            .root = try allocator.dupe(u8, root),
            .log = log,
            .state = try allocator.dupe(u8, ""),
            .read_only = read_only,
        };
        errdefer {
            allocator.free(self.root);
            allocator.free(self.state);
        }
        var restored_checkpoint = false;
        if (self.log.checkpoint_valid) {
            const image_path = try allocator.print("{s}/state/catalog-{d}.bin", .{ root, self.log.generation % 2 });
            defer allocator.free(image_path);
            const image_bytes = std.Io.Dir.cwd().readFileAlloc(io, image_path, allocator, .limited(checkpoint_image.max_image_bytes)) catch null;
            if (image_bytes) |owned| {
                defer allocator.free(owned);
                if (checkpoint_image.decode(owned)) |image| {
                    if (image.generation == self.log.generation and
                        image.last_sequence == self.log.checkpoint_sequence and
                        image.committed_transactions == self.log.checkpoint_transactions and
                        image.committed_operations == self.log.checkpoint_operations and
                        std.mem.eql(u8, &image.log_digest, &self.log.checkpoint_digest))
                    {
                        const restored = try allocator.dupe(u8, image.state);
                        allocator.free(self.state);
                        self.state = restored;
                        restored_checkpoint = true;
                    }
                } else |_| {}
            }
        }
        if (restored_checkpoint) {
            _ = try self.log.replayAfterCheckpoint(&self, Engine.applyRecoveredOperation);
        } else {
            _ = try self.log.replay(&self, Engine.applyRecoveredOperation);
        }

        // One-time migration: the old text manifest is read only when the WAL
        // contains no committed transactions. It is never written by new code.
        if (self.log.committed_transactions == 0) {
            const legacy = try manifest.read(allocator, io, root, "state/working.manifest");
            defer allocator.free(legacy);
            if (legacy.len != 0) {
                if (read_only) {
                    const restored = try allocator.dupe(u8, legacy);
                    allocator.free(self.state);
                    self.state = restored;
                } else {
                    const payload = try allocator.alloc(u8, legacy.len + 1);
                    defer allocator.free(payload);
                    payload[0] = state_operation;
                    @memcpy(payload[1..], legacy);
                    try self.commitOperation(payload);
                }
            }
        }
        return self;
    }

    pub fn deinit(self: *Engine) void {
        self.log.deinit();
        self.allocator.free(self.state);
        self.allocator.free(self.root);
    }

    fn transactionId(self: *Engine, payload: []const u8) [16]u8 {
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        var seq: [8]u8 = undefined;
        std.mem.writeInt(u64, &seq, self.log.next_sequence, .little);
        hasher.update(&seq);
        hasher.update(payload);
        var digest: [32]u8 = undefined;
        hasher.final(&digest);
        var id: [16]u8 = undefined;
        @memcpy(&id, digest[0..16]);
        return id;
    }

    fn commitOperation(self: *Engine, payload: []const u8) !void {
        if (self.read_only) return error.ReadOnly;
        if (self.log.poisoned) return error.WriterPoisoned;
        if (payload.len > max_state_bytes + 258) return error.StateTooLarge;
        const id = self.transactionId(payload);
        try self.log.beginReserved(id, payload.len);
        errdefer self.log.abort();
        try self.log.operation(payload);
        try self.log.commit();
        // The commit record is durable. Publish in-memory state only afterwards.
        self.applyRecoveredOperation(id, payload) catch |err| {
            self.log.poisoned = true;
            return err;
        };
        self.log.checkpoint() catch |err| {
            std.debug.print("kokob: checkpoint deferred: {s}\n", .{@errorName(err)});
            return;
        };
        const image = checkpoint_image.encode(self.allocator, .{
            .generation = self.log.generation,
            .last_sequence = self.log.checkpoint_sequence,
            .committed_transactions = self.log.committed_transactions,
            .committed_operations = self.log.committed_operations,
            .log_digest = self.log.checkpoint_digest,
            .state = self.state,
        }) catch |err| {
            std.debug.print("kokob: catalog checkpoint image deferred: {s}\n", .{@errorName(err)});
            return;
        };
        defer self.allocator.free(image);
        const image_path = self.allocator.print("{s}/state/catalog-{d}.bin", .{ self.root, self.log.generation % 2 }) catch |err| {
            std.debug.print("kokob: catalog checkpoint path deferred: {s}\n", .{@errorName(err)});
            return;
        };
        defer self.allocator.free(image_path);
        self.log.backend.atomicWrite(image_path, image) catch |err| {
            std.debug.print("kokob: catalog checkpoint image deferred: {s}\n", .{@errorName(err)});
        };
    }

    fn applyRecoveredOperation(self: *Engine, _: [16]u8, payload: []const u8) !void {
        if (payload.len == 0) return error.InvalidOperation;
        switch (payload[0]) {
            state_operation => {
                const next = try self.allocator.dupe(u8, payload[1..]);
                self.allocator.free(self.state);
                self.state = next;
            },
            put_operation => {
                if (payload.len < 3 + 64) return error.InvalidOperation;
                const key_len = std.mem.readInt(u16, payload[1..3], .little);
                if (key_len == 0 or key_len > 180 or payload.len != 3 + key_len + 64) return error.InvalidOperation;
                const logical_key = payload[3 .. 3 + key_len];
                const digest = payload[3 + key_len ..];
                if (!key.isSafeName(logical_key)) return error.InvalidKey;
                const next = try manifest.upsert(self.allocator, self.state, logical_key, digest);
                self.allocator.free(self.state);
                self.state = next;
            },
            snapshot_operation => {
                if (payload.len < 3) return error.InvalidOperation;
                const name_len = std.mem.readInt(u16, payload[1..3], .little);
                if (name_len == 0 or payload.len < 3 + name_len) return error.InvalidOperation;
                const name = payload[3 .. 3 + name_len];
                if (!key.isSafeName(name)) return error.InvalidSnapshotName;
                const data = payload[3 + name_len ..];
                const path = try self.allocator.print("{s}/snapshots/{s}.manifest", .{ self.root, name });
                defer self.allocator.free(path);
                try self.log.backend.atomicWrite(path, data);
            },
            else => return error.UnknownOperation,
        }
    }

    pub fn putFile(self: *Engine, logical_key: []const u8, input_path: []const u8) !void {
        if (self.read_only) return error.ReadOnly;
        if (!key.isSafeName(logical_key)) return error.InvalidKey;
        const data = try std.Io.Dir.cwd().readFileAlloc(self.io, input_path, self.allocator, .limited(objects.max_object_bytes));
        defer self.allocator.free(data);
        const digest = try objects.put(self.allocator, self.io, self.root, data);
        const payload = try self.allocator.alloc(u8, 3 + logical_key.len + digest.len);
        defer self.allocator.free(payload);
        payload[0] = put_operation;
        std.mem.writeInt(u16, payload[1..3], @intCast(logical_key.len), .little);
        @memcpy(payload[3 .. 3 + logical_key.len], logical_key);
        @memcpy(payload[3 + logical_key.len ..], &digest);
        try self.commitOperation(payload);
        std.debug.print("stored {s} ({d} bytes, sha256:{s})\n", .{ logical_key, data.len, &digest });
    }

    pub fn getFile(self: *Engine, logical_key: []const u8, output_path: []const u8) !void {
        if (self.log.poisoned) return error.WriterPoisoned;
        const digest = manifest.find(self.state, logical_key) orelse return error.KeyNotFound;
        const data = try objects.get(self.allocator, self.io, self.root, digest);
        defer self.allocator.free(data);
        try std.Io.Dir.cwd().writeFile(self.io, .{ .sub_path = output_path, .data = data });
    }

    pub fn snapshot(self: *Engine, name: []const u8) !void {
        if (self.read_only) return error.ReadOnly;
        if (!key.isSafeName(name) or name.len > 255) return error.InvalidSnapshotName;
        const payload = try self.allocator.alloc(u8, 3 + name.len + self.state.len);
        defer self.allocator.free(payload);
        payload[0] = snapshot_operation;
        std.mem.writeInt(u16, payload[1..3], @intCast(name.len), .little);
        @memcpy(payload[3 .. 3 + name.len], name);
        @memcpy(payload[3 + name.len ..], self.state);
        try self.commitOperation(payload);
    }

    pub fn restore(self: *Engine, name: []const u8) !void {
        if (self.read_only) return error.ReadOnly;
        const data = try snapshots.read(self.allocator, self.io, self.root, name);
        defer self.allocator.free(data);
        const payload = try self.allocator.alloc(u8, data.len + 1);
        defer self.allocator.free(payload);
        payload[0] = state_operation;
        @memcpy(payload[1..], data);
        try self.commitOperation(payload);
    }

    pub fn listSnapshots(self: *Engine) !void {
        if (self.log.poisoned) return error.WriterPoisoned;
        try snapshots.list(self.allocator, self.io, self.root);
    }

    pub fn verify(self: *Engine) !usize {
        if (self.log.poisoned) return error.WriterPoisoned;
        try self.log.verifyIntegrity();
        var checked: usize = 0;
        var lines = std.mem.splitScalar(u8, self.state, '\n');
        while (lines.next()) |line| {
            if (line.len == 0) continue;
            const tab = std.mem.indexOfScalar(u8, line, '\t') orelse return error.InvalidManifest;
            try objects.verify(self.allocator, self.io, self.root, line[tab + 1 ..]);
            checked += 1;
        }
        return checked;
    }

    pub fn checkpointValid(self: *const Engine) bool {
        return self.log.checkpoint_valid;
    }
};


test "engine put is visible only after commit and survives close reopen" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/store", .{tmp.sub_path});
    defer a.free(root);
    const input_path = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/input.bin", .{tmp.sub_path});
    defer a.free(input_path);
    const output_path = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/output.bin", .{tmp.sub_path});
    defer a.free(output_path);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = input_path, .data = "durable engine payload" });

    {
        var engine = try Engine.open(a, std.testing.io, root);
        try engine.putFile("sample", input_path);
        try std.testing.expectEqual(@as(usize, 1), try engine.verify());
        engine.deinit();
    }
    {
        var reopened = try Engine.open(a, std.testing.io, root);
        try std.testing.expectEqual(@as(usize, 1), try reopened.verify());
        try reopened.getFile("sample", output_path);
        const output = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, output_path, a, .limited(1024));
        defer a.free(output);
        try std.testing.expectEqualStrings("durable engine payload", output);
        try std.testing.expect(reopened.checkpointValid());
        reopened.deinit();
    }
}


test "multiple read-only engines share a stable committed view" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/readonly-store", .{tmp.sub_path});
    defer a.free(root);
    const input = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/readonly-input", .{tmp.sub_path});
    defer a.free(input);
    const output = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/readonly-output", .{tmp.sub_path});
    defer a.free(output);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = input, .data = "reader-visible-commit" });
    {
        var writer = try Engine.open(a, std.testing.io, root);
        try writer.putFile("visible", input);
        writer.deinit();
    }
    var reader_a = try Engine.openReadOnly(a, std.testing.io, root);
    defer reader_a.deinit();
    var reader_b = try Engine.openReadOnly(a, std.testing.io, root);
    defer reader_b.deinit();
    try std.testing.expect(reader_a.read_only);
    try std.testing.expect(reader_b.read_only);
    try reader_a.getFile("visible", output);
    const actual = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, output, a, .limited(1024));
    defer a.free(actual);
    try std.testing.expectEqualStrings("reader-visible-commit", actual);
    try std.testing.expectError(error.ReadOnly, reader_a.putFile("blocked", input));
    try std.testing.expectError(error.ReadOnly, reader_b.snapshot("blocked"));
}
