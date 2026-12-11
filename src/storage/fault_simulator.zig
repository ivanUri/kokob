const std = @import("std");
const format = @import("../core/format.zig");
const segment = @import("segment.zig");

pub const FaultBackend = struct {
    allocator: std.mem.Allocator,
    volatile_bytes: std.ArrayList(u8) = .empty,
    durable: std.ArrayList(u8) = .empty,
    fail_after_bytes: ?usize = null,
    max_write_size: usize = std.math.maxInt(usize),
    fail_sync: bool = false,
    written: usize = 0,

    pub fn deinit(self: *FaultBackend) void {
        self.volatile_bytes.deinit(self.allocator);
        self.durable.deinit(self.allocator);
    }
    pub fn writeAll(self: *FaultBackend, bytes: []const u8) !void {
        var offset: usize = 0;
        while (offset < bytes.len) {
            if (self.fail_after_bytes) |limit| {
                if (self.written >= limit) return error.InjectedWriteFailure;
            }
            const allowed = if (self.fail_after_bytes) |limit|
                @min(bytes.len - offset, @min(self.max_write_size, limit - self.written))
            else
                @min(bytes.len - offset, self.max_write_size);
            if (allowed == 0) return error.InjectedWriteFailure;
            try self.volatile_bytes.appendSlice(self.allocator, bytes[offset .. offset + allowed]);
            offset += allowed;
            self.written += allowed;
        }
    }
    pub fn sync(self: *FaultBackend) !void {
        if (self.fail_sync) return error.InjectedSyncFailure;
        self.durable.clearRetainingCapacity();
        try self.durable.appendSlice(self.allocator, self.volatile_bytes.items);
    }
    pub fn crash(self: *FaultBackend) ![]u8 {
        self.volatile_bytes.clearRetainingCapacity();
        try self.volatile_bytes.appendSlice(self.allocator, self.durable.items);
        return self.allocator.dupe(u8, self.durable.items);
    }
};

test "short writes retry and sync is durability boundary" {
    const a = std.testing.allocator;
    var backend = FaultBackend{ .allocator = a, .max_write_size = 2 };
    defer backend.deinit();
    try backend.writeAll("abcdef");
    try backend.sync();
    const bytes = try backend.crash();
    defer a.free(bytes);
    try std.testing.expectEqualStrings("abcdef", bytes);
}
test "sync failure drops volatile_bytes bytes on simulated crash" {
    const a = std.testing.allocator;
    var backend = FaultBackend{ .allocator = a, .fail_sync = true };
    defer backend.deinit();
    try backend.writeAll("volatile_bytes");
    try std.testing.expectError(error.InjectedSyncFailure, backend.sync());
    const bytes = try backend.crash();
    defer a.free(bytes);
    try std.testing.expectEqual(@as(usize, 0), bytes.len);
}
test "all partial prefixes of a frame are ignored as torn tail" {
    const a = std.testing.allocator;
    const encoded = try format.encodeFrame(a, .blob, 0, 1, segment.zero_digest, "persist");
    defer a.free(encoded);
    for (0..encoded.len) |cut| {
        const partial = try a.dupe(u8, encoded[0..cut]);
        const scan = try segment.scanBytes(a, partial, true);
        defer scan.deinit(a);
        try std.testing.expectEqual(@as(u64, 0), scan.record_count);
    }
}
