const std = @import("std");
const pack = @import("pack.zig");
pub const Locator = struct {
    pack_id: u64, offset: u64, length: u32, stored_length: u32, codec: pack.Codec,
    pub fn packId(self: Locator) @import("../core/ids.zig").PackId { return .{ .number = self.pack_id }; }
};
pub const Index = struct {
    entries: std.AutoHashMap([32]u8, Locator),
    physical_records: u64 = 0,
    physical_stored_bytes: u64 = 0,
    pub const max_entries = 1024 * 1024;

    pub fn init(a: std.mem.Allocator) Index {
        return .{ .entries = std.AutoHashMap([32]u8, Locator).init(a) };
    }
    pub fn deinit(self: *Index) void { self.entries.deinit(); }
    pub fn findChunk(self: *const Index, digest: @import("../core/ids.zig").ChunkId) ?Locator { return self.find(digest.sha256); }
    pub fn find(self: *const Index, digest: [32]u8) ?Locator { return self.entries.get(digest); }

    pub fn add(self: *Index, digest: [32]u8, locator: Locator) !void {
        if (self.entries.contains(digest)) return;
        if (self.entries.count() >= max_entries) return error.IndexLimit;
        try self.entries.put(digest, locator);
    }

    /// Rebuild from a complete validated pack. Duplicate content retains its first locator.
    pub fn scan(self: *Index, pack_id: u64, bytes: []const u8) !void {
        const bounds = try pack.bounds(bytes);
        var offset = bounds.start;
        while (offset < bounds.end) {
            const header = try pack.parseHeader(bytes[offset..bounds.end]);
            const decoded = try pack.decodeOwned(self.entries.allocator, bytes[0..bounds.end], offset);
            defer self.entries.allocator.free(decoded);
            try self.add(header.digest, .{ .pack_id = pack_id, .offset = offset, .length = header.logical, .stored_length = header.stored, .codec = header.codec });
            self.physical_records += 1;
            self.physical_stored_bytes += header.stored;
            offset += header.size + header.stored;
        }
    }
};

test "index rebuild deduplicates repeated records" {
    const a = std.testing.allocator;
    const bytes = try pack.encode(a, "same");
    defer a.free(bytes);
    var index = Index.init(a);
    defer index.deinit();
    try index.scan(1, bytes);
    try index.scan(2, bytes);
    const record = try pack.decode(bytes, 0);
    try std.testing.expectEqual(@as(usize, 1), index.entries.count());
    try std.testing.expectEqual(@as(u64, 1), index.find(record.digest).?.pack_id);
}
