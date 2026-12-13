//! Optional, derived P2 checkpoint envelope. Never authoritative.
const std = @import("std");
const version = @import("version_state.zig");
const Sha = std.crypto.hash.sha2.Sha256;
pub const magic = "KOVC";
pub const format_version: u16 = 1;
pub const header_size: usize = 88;
pub const footer_size: usize = 32;
pub const max_image_bytes = header_size + version.max_projection_bytes + footer_size;
pub const filename = "version-shadow.bin";

pub const Anchor = struct {
    generation: u64,
    sequence: u64,
    transactions: u64,
    operations: u64,
    digest: [32]u8,

    pub fn eql(self: Anchor, other: Anchor) bool {
        return self.generation == other.generation and self.sequence == other.sequence and
            self.transactions == other.transactions and self.operations == other.operations and
            std.mem.eql(u8, &self.digest, &other.digest);
    }
};
pub const Image = struct { anchor: Anchor, journal: []const u8, events: u32 };

pub const Status = enum { no_anchor, missing, invalid, stale, prefix_mismatch, suffix_mismatch, matched };
pub const Report = struct {
    status: Status,
    anchor: ?Anchor = null,
    candidate_anchor: ?Anchor = null,
    image_bytes: usize = 0,
    prefix_events: usize = 0,
    suffix_operations: u64 = 0,
    final_events: usize = 0,
    /// Candidate is never used to initialize the live Engine.
    recovery_source: []const u8 = "wal",
};

fn validateAnchor(anchor: Anchor) !void {
    if (anchor.generation == 0) return error.InvalidVersionCheckpoint;
    if (anchor.sequence == 0) {
        if (anchor.transactions != 0 or anchor.operations != 0 or !std.mem.eql(u8, &anchor.digest, &@as([32]u8, @splat(0)))) return error.InvalidVersionCheckpoint;
    } else if (anchor.operations > anchor.sequence or anchor.transactions > (anchor.sequence-anchor.operations)/2) {
        return error.InvalidVersionCheckpoint;
    }
}
pub fn encode(a: std.mem.Allocator, anchor: Anchor, state: *const version.State) ![]u8 {
    try validateAnchor(anchor);
    const journal = try state.encode();
    defer state.allocator.free(journal);
    if (journal.len > version.max_projection_bytes or (state.projection == null and state.events.items.len > version.max_events)) return error.VersionCheckpointLimit;
    const out = try a.alloc(u8, header_size + journal.len + footer_size);
    @memset(out[0..header_size], 0);
    @memcpy(out[0..4], magic);
    std.mem.writeInt(u16, out[4..6], format_version, .little);
    std.mem.writeInt(u16, out[6..8], @intCast(header_size), .little);
    std.mem.writeInt(u64, out[8..16], anchor.generation, .little);
    std.mem.writeInt(u64, out[16..24], anchor.sequence, .little);
    std.mem.writeInt(u64, out[24..32], anchor.transactions, .little);
    std.mem.writeInt(u64, out[32..40], anchor.operations, .little);
    @memcpy(out[40..72], &anchor.digest);
    std.mem.writeInt(u64, out[72..80], journal.len, .little);
    std.mem.writeInt(u32, out[80..84], @intCast(state.events.items.len), .little);
    @memcpy(out[header_size..][0..journal.len], journal);
    Sha.hash(out[0..out.len-footer_size], out[out.len-footer_size..][0..32], .{});
    return out;
}
/// Borrows journal from bytes. Decode the journal separately before comparing
/// the derived projection. A valid hash alone is not proof of WAL equivalence.
pub fn decode(bytes: []const u8) !Image {
    if (bytes.len < header_size + 44 + footer_size or bytes.len > max_image_bytes or
        !std.mem.eql(u8, bytes[0..4], magic)) return error.InvalidVersionCheckpoint;
    if (std.mem.readInt(u16, bytes[4..6], .little) != format_version) return error.UnsupportedVersionCheckpoint;
    if (std.mem.readInt(u16, bytes[6..8], .little) != header_size or std.mem.readInt(u32, bytes[84..88], .little) != 0) return error.InvalidVersionCheckpoint;
    const len = std.mem.readInt(u64, bytes[72..80], .little);
    const count = std.mem.readInt(u32, bytes[80..84], .little);
    if (len != bytes.len-header_size-footer_size or count > version.max_events) return error.InvalidVersionCheckpoint;
    var actual: [32]u8 = undefined;
    Sha.hash(bytes[0..bytes.len-footer_size], &actual, .{});
    if (!std.mem.eql(u8, &actual, bytes[bytes.len-footer_size..])) return error.VersionCheckpointChecksumMismatch;
    const anchor: Anchor = .{
        .generation = std.mem.readInt(u64, bytes[8..16], .little),
        .sequence = std.mem.readInt(u64, bytes[16..24], .little),
        .transactions = std.mem.readInt(u64, bytes[24..32], .little),
        .operations = std.mem.readInt(u64, bytes[32..40], .little),
        .digest = bytes[40..72].*,
    };
    try validateAnchor(anchor);
    const journal = bytes[header_size..bytes.len-footer_size];
    if (std.mem.eql(u8, journal[0..8], "KOVJ\x01\x00\x00\x00")) {
        if (std.mem.readInt(u32, journal[8..12], .little) != count) return error.InvalidVersionCheckpoint;
    } else if (!std.mem.eql(u8, journal[0..8], "KOVP\x01\x00\x00\x00")) {
        return error.InvalidVersionCheckpoint;
    }
    return .{ .anchor = anchor, .journal = journal, .events = count };
}

test "version checkpoint roundtrip, bounded framing and corruption" {
    const a = std.testing.allocator;
    var state = version.State.init(a); defer state.deinit();
    const ev = try @import("version_event.zig").namespaceEvent(a, "demo"); defer a.free(ev);
    try state.apply(ev);
    const anchor: Anchor = .{ .generation = 2, .sequence = 3, .transactions = 1, .operations = 1, .digest = @splat(1) };
    const bytes = try encode(a, anchor, &state); defer a.free(bytes);
    const image = try decode(bytes);
    try std.testing.expect(anchor.eql(image.anchor));
    var restored = try version.State.decode(a, image.journal); defer restored.deinit();
    try std.testing.expect(restored.equivalent(&state));
    for (0..bytes.len) |n| try std.testing.expectError(error.InvalidVersionCheckpoint, decode(bytes[0..n]));
    bytes[header_size+12] ^= 1;
    try std.testing.expectError(error.VersionCheckpointChecksumMismatch, decode(bytes));
    bytes[header_size+12] ^= 1;
    bytes[4] = 99;
    try std.testing.expectError(error.UnsupportedVersionCheckpoint, decode(bytes));
}


test "checkpoint preserves revision ordinals, snapshot heads, tags and pins" {
    const a = std.testing.allocator;
    const ev = @import("version_event.zig");
    var state = version.State.init(a); defer state.deinit();
    const ns = ev.namespaceId("demo");
    const first = try ev.namespaceEvent(a, "demo"); defer a.free(first);
    try state.apply(first);
    const rev_event = try ev.revisionEvent(a, ns, "item", null, .{ .sha256 = @splat(5) }, "meta"); defer a.free(rev_event);
    try state.apply(rev_event);
    const rev = state.head(ns, "item").?;
    const items = try state.capture(a, ns); defer a.free(items);
    const snap = try ev.snapshotEvent(a, ns, "saved", true, items, "snapshot"); defer a.free(snap);
    try state.apply(snap);
    const tag = try ev.tagEvent(a, ns, "tag", .{ .revision = rev.id }); defer a.free(tag);
    try state.apply(tag);
    const pin = try ev.pinEvent(a, .{ .sha256 = @splat(5) }, true); defer a.free(pin);
    try state.apply(pin);
    const deleted = try ev.revisionEvent(a, ns, "item", rev.id, null, "deleted"); defer a.free(deleted);
    try state.apply(deleted);
    const restore = try ev.restoreEvent(a, ev.snapshotId(ns, "saved")); defer a.free(restore);
    try state.apply(restore);
    const anchor: Anchor = .{ .generation = 7, .sequence = 21, .transactions = 7, .operations = 7, .digest = @splat(2) };
    const bytes = try encode(a, anchor, &state); defer a.free(bytes);
    const image = try decode(bytes);
    var restored = try version.State.decode(a, image.journal); defer restored.deinit();
    try std.testing.expect(state.equivalent(&restored));
    try std.testing.expectEqual(rev.id, restored.head(ns, "item").?.id);
    try std.testing.expectEqual(@as(usize, 1), restored.pins.count());
    try std.testing.expect(restored.last(ns, "item") != null);
}
