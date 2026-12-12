const std = @import("std");

/// SE16 prototype: deterministic bounded block-fingerprint index. It stores
/// only research locators and is not a production retention or identity index.
pub const Digest = [32]u8;
pub const block_size = 32;
pub const max_candidates = 8;
pub const Record = struct { digest: Digest, bytes: []const u8 };
pub const Candidate = struct { digest: Digest, offset: u32, fingerprint: u64 };

pub fn fingerprint(bytes: []const u8) u64 {
    return std.hash.Wyhash.hash(0, bytes);
}

pub fn build(a: std.mem.Allocator, records: []const Record) ![]Candidate {
    if (records.len > 65_536) return error.Limit;
    var out: std.ArrayList(Candidate) = .empty;
    errdefer out.deinit(a);
    for (records) |record| {
        var offset: usize = 0;
        while (offset < record.bytes.len) : (offset += block_size) {
            const block_end = @min(offset + block_size, record.bytes.len);
            try out.append(a, .{
                .digest = record.digest,
                .offset = @intCast(offset),
                .fingerprint = fingerprint(record.bytes[offset..block_end]),
            });
        }
    }
    return out.toOwnedSlice(a);
}

pub fn query(a: std.mem.Allocator, entries: []const Candidate, bytes: []const u8, limit: usize) ![]Candidate {
    if (limit == 0 or limit > max_candidates) return error.Limit;
    const needle = fingerprint(bytes);
    var out: std.ArrayList(Candidate) = .empty;
    errdefer out.deinit(a);
    for (entries) |entry| {
        if (entry.fingerprint == needle) {
            try out.append(a, entry);
            if (out.items.len == limit) break;
        }
    }
    return out.toOwnedSlice(a);
}

/// Verify candidates against the original records before returning them. The
/// plain query is intentionally a cheap fingerprint prefilter; this helper is
/// the safe research path when callers need false-positive rejection.
pub fn queryVerified(a: std.mem.Allocator, entries: []const Candidate, records: []const Record, bytes: []const u8, limit: usize) ![]Candidate {
    if (limit == 0 or limit > max_candidates) return error.Limit;
    if (bytes.len > block_size) return error.Limit;
    const needle = fingerprint(bytes);
    var out: std.ArrayList(Candidate) = .empty;
    errdefer out.deinit(a);
    for (entries) |entry| {
        if (entry.fingerprint != needle) continue;
        for (records) |record| {
            if (!std.mem.eql(u8, &record.digest, &entry.digest)) continue;
            const offset: usize = entry.offset;
            if (offset > record.bytes.len or bytes.len > record.bytes.len - offset) break;
            if (std.mem.eql(u8, record.bytes[offset .. offset + bytes.len], bytes)) {
                try out.append(a, entry);
            }
            break;
        }
        if (out.items.len == limit) break;
    }
    return out.toOwnedSlice(a);
}

test "similarity index returns bounded deterministic candidates" {
    const a = std.testing.allocator;
    const bytes = "abcdefghijklmnopqrstuvwxyz012345";
    const records = [_]Record{.{ .digest = @splat(1), .bytes = bytes }};
    const entries = try build(a, &records);
    defer a.free(entries);
    const matches = try query(a, entries, bytes, 1);
    defer a.free(matches);
    try std.testing.expectEqual(@as(usize, 1), matches.len);
    try std.testing.expectEqual(@as(u32, 0), matches[0].offset);
    try std.testing.expectEqual(fingerprint(bytes), matches[0].fingerprint);
}

test "similarity index enforces candidate bound" {
    try std.testing.expectError(error.Limit, query(std.testing.allocator, &.{}, "x", max_candidates + 1));
}

test "similarity index verifies candidate bytes before returning matches" {
    const a = std.testing.allocator;
    const bytes = "abcdefghijklmnopqrstuvwxyz012345";
    const record = Record{ .digest = @splat(7), .bytes = bytes };
    const entries = try build(a, &.{record});
    defer a.free(entries);
    const verified = try queryVerified(a, entries, &.{record}, bytes, 1);
    defer a.free(verified);
    try std.testing.expectEqual(@as(usize, 1), verified.len);

    const altered = "abcdefghijklmnopqrstuvwxyz01234X";
    const rejected = try queryVerified(a, entries, &.{record}, altered, 1);
    defer a.free(rejected);
    try std.testing.expectEqual(@as(usize, 0), rejected.len);
}
