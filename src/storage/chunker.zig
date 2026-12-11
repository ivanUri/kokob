const std = @import("std");

pub const Algorithm = enum(u8) { fixed_v1 = 1, gear_v1 = 2 };
pub const Config = struct {
    algorithm: Algorithm = .gear_v1,
    min: u32 = 16 * 1024,
    avg: u32 = 64 * 1024,
    max: u32 = 256 * 1024,

    pub fn validate(self: Config) !void {
        if (self.min == 0 or self.min > self.avg or self.avg > self.max or self.max > 4 * 1024 * 1024 or !std.math.isPowerOfTwo(self.avg)) return error.InvalidChunkConfig;
    }
};

fn gearValue(byte: u8) u64 {
    var x = @as(u64, byte) +% 0x9e3779b97f4a7c15;
    x = (x ^ (x >> 30)) *% 0xbf58476d1ce4e5b9;
    x = (x ^ (x >> 27)) *% 0x94d049bb133111eb;
    return x ^ (x >> 31);
}

const gear_table: [256]u64 = blk: {
    @setEvalBranchQuota(10000);
    var table: [256]u64 = undefined;
    for (&table, 0..) |*value, i| value.* = gearValue(@intCast(i));
    break :blk table;
};
pub const Chunker = struct {
    config: Config,
    length: u32 = 0,
    rolling: u64 = 0,

    pub fn init(config: Config) !Chunker {
        try config.validate();
        return .{ .config = config };
    }

    /// Returns completed chunk length, or null. Feed bytes in order across arbitrary buffers.
    pub fn push(self: *Chunker, byte: u8) ?u32 {
        self.length += 1;
        self.rolling = (self.rolling << 1) +% gear_table[byte];
        const cut = switch (self.config.algorithm) {
            .fixed_v1 => self.length == self.config.avg,
            .gear_v1 => self.length >= self.config.max or (self.length >= self.config.min and (self.rolling & (@as(u64, self.config.avg) - 1)) == 0),
        };
        return if (cut) self.finish() else null;
    }

    pub fn finish(self: *Chunker) ?u32 {
        if (self.length == 0) return null;
        const n = self.length;
        self.length = 0;
        self.rolling = 0;
        return n;
    }
};

test "fixed boundaries and final remainder" {
    var c = try Chunker.init(.{ .algorithm = .fixed_v1, .min = 2, .avg = 4, .max = 8 });
    for (0..3) |_| try std.testing.expect(c.push(0) == null);
    try std.testing.expectEqual(@as(?u32, 4), c.push(0));
    try std.testing.expect(c.push(1) == null);
    try std.testing.expectEqual(@as(?u32, 1), c.finish());
    try std.testing.expect(c.finish() == null);
}

test "gear boundaries deterministic and bounded" {
    const config: Config = .{ .min = 16, .avg = 64, .max = 256 };
    var a = try Chunker.init(config);
    var b = try Chunker.init(config);
    var total: usize = 0;
    for (0..10000) |i| {
        const byte: u8 = @truncate(i *% 73);
        const cut = a.push(byte);
        try std.testing.expectEqual(cut, b.push(byte));
        if (cut) |n| {
            try std.testing.expect(n >= config.min and n <= config.max);
            total += n;
        }
    }
    total += a.finish() orelse 0;
    try std.testing.expectEqual(@as(usize, 10000), total);
}

test "gear chunker golden vector and split equivalence" {
    const config: Config = .{ .min = 4, .avg = 8, .max = 16 };
    const input = "the quick brown fox jumps over the lazy dog";
    var a = try Chunker.init(config);
    var b = try Chunker.init(config);
    var expected: std.ArrayList(u32) = .empty;
    defer expected.deinit(std.testing.allocator);
    var actual: std.ArrayList(u32) = .empty;
    defer actual.deinit(std.testing.allocator);
    for (input) |byte| if (a.push(byte)) |n| { try expected.append(std.testing.allocator, n); };
    if (a.finish()) |n| try expected.append(std.testing.allocator, n);
    var offset: usize = 0;
    while (offset < input.len) {
        const end = @min(offset + 3, input.len);
        for (input[offset..end]) |byte| if (b.push(byte)) |n| { try actual.append(std.testing.allocator, n); };
        offset = end;
    }
    if (b.finish()) |n| try actual.append(std.testing.allocator, n);
    try std.testing.expectEqualSlices(u32, &.{ 16, 9, 16, 2 }, expected.items);
    try std.testing.expectEqualSlices(u32, expected.items, actual.items);
}
