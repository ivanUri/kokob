const std = @import("std");
const chunker = @import("chunker");
const delta = @import("delta.zig");
const delta_wire = @import("delta_wire.zig");

const allocator = std.heap.page_allocator;
const default_bytes = 256 * 1024;
const default_versions = 30;
const default_edit_bytes = 100;

const Options = struct {
    bytes: usize = default_bytes,
    versions: usize = default_versions,
    edit_bytes: usize = default_edit_bytes,
};

fn parsePositive(text: []const u8, name: []const u8) !usize {
    const value = try std.fmt.parseInt(usize, text, 10);
    if (value == 0) {
        std.log.err("{s} must be positive", .{name});
        return error.InvalidArgument;
    }
    return value;
}

fn parseOptions(args: []const []const u8) !Options {
    var result = Options{};
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--bytes")) {
            i += 1;
            if (i == args.len) return error.InvalidArgument;
            result.bytes = try parsePositive(args[i], "bytes");
        } else if (std.mem.eql(u8, args[i], "--versions")) {
            i += 1;
            if (i == args.len) return error.InvalidArgument;
            result.versions = try parsePositive(args[i], "versions");
        } else if (std.mem.eql(u8, args[i], "--edit-bytes")) {
            i += 1;
            if (i == args.len) return error.InvalidArgument;
            result.edit_bytes = try parsePositive(args[i], "edit-bytes");
        } else {
            std.log.err("unknown argument: {s}", .{args[i]});
            return error.InvalidArgument;
        }
    }
    if (result.bytes > delta.max_bytes or result.versions > 1024 or result.edit_bytes > result.bytes) {
        return error.InvalidArgument;
    }
    return result;
}

fn fillCorpus(bytes: []u8) void {
    var state: u64 = 0x4b4f4b42;
    for (bytes) |*byte| {
        state = state *% 6364136223846793005 +% 1442695040888963407;
        byte.* = @truncate(state >> 32);
    }
}

fn editCorpus(bytes: []u8, version: usize, edit_bytes: usize) void {
    if (edit_bytes == 0) return;
    const start = (version *% 7919) % (bytes.len - edit_bytes + 1);
    for (bytes[start .. start + edit_bytes], 0..) |*byte, index| {
        byte.* ^= @truncate((version *% 31) + index + 1);
    }
}

fn addChunks(data: []const u8, config: chunker.Config, seen: *std.AutoHashMap([32]u8, usize)) !void {
    var cutter = try chunker.Chunker.init(config);
    var start: usize = 0;
    for (data, 0..) |byte, index| {
        if (cutter.push(byte) != null) {
            const end = index + 1;
            var digest: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(data[start..end], &digest, .{});
            const entry = try seen.getOrPut(digest);
            if (!entry.found_existing) entry.value_ptr.* = end - start;
            start = end;
        }
    }
    if (start < data.len) {
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(data[start..], &digest, .{});
        const entry = try seen.getOrPut(digest);
        if (!entry.found_existing) entry.value_ptr.* = data.len - start;
    }
}

fn totalPayloadBytes(seen: *std.AutoHashMap([32]u8, usize)) usize {
    var result: usize = 0;
    var iterator = seen.valueIterator();
    while (iterator.next()) |size| result += size.*;
    return result;
}

fn now(io: std.Io) i96 {
    return std.Io.Clock.Timestamp.now(io, .awake).raw.nanoseconds;
}

fn elapsed(start: i96, end: i96) u64 {
    return @intCast(end - start);
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const options = try parseOptions(args);

    const previous = try allocator.alloc(u8, options.bytes);
    defer allocator.free(previous);
    const current = try allocator.alloc(u8, options.bytes);
    defer allocator.free(current);
    fillCorpus(previous);

    const fixed = chunker.Config{ .algorithm = .fixed_v1, .min = 64 * 1024, .avg = 64 * 1024, .max = 64 * 1024 };
    const gear = chunker.Config{ .algorithm = .gear_v1, .min = 16 * 1024, .avg = 64 * 1024, .max = 256 * 1024 };
    var fixed_seen = std.AutoHashMap([32]u8, usize).init(allocator);
    defer fixed_seen.deinit();
    var gear_seen = std.AutoHashMap([32]u8, usize).init(allocator);
    defer gear_seen.deinit();
    try addChunks(previous, fixed, &fixed_seen);
    try addChunks(previous, gear, &gear_seen);
    var delta_bytes: usize = 0;
    var wire_bytes: usize = 0;
    var delta_ns: u64 = 0;
    var wire_ns: u64 = 0;

    for (1..options.versions + 1) |version| {
        @memcpy(current, previous);
        editCorpus(current, version, options.edit_bytes);
        try addChunks(current, fixed, &fixed_seen);
        try addChunks(current, gear, &gear_seen);

        const delta_start = now(init.io);
        const encoded = try delta.encode(allocator, previous, current);
        const delta_end = now(init.io);
        defer encoded.deinit(allocator);
        delta_ns += elapsed(delta_start, delta_end);
        const reconstructed = try delta.decode(allocator, previous, encoded);
        defer allocator.free(reconstructed);
        if (!std.mem.eql(u8, reconstructed, current)) return error.ReconstructionMismatch;
        delta_bytes += encoded.encodedCost();

        const wire_start = now(init.io);
        const wire = try delta_wire.encode(allocator, previous, current);
        const wire_end = now(init.io);
        defer allocator.free(wire);
        wire_ns += elapsed(wire_start, wire_end);
        const wire_reconstructed = try delta_wire.decode(allocator, previous, wire);
        defer allocator.free(wire_reconstructed);
        if (!std.mem.eql(u8, wire_reconstructed, current)) return error.ReconstructionMismatch;
        wire_bytes += wire.len;

        @memcpy(previous, current);
    }

    const version_count = options.versions + 1;
    const json = try std.json.Stringify.valueAlloc(allocator, .{
        .status = "pass",
        .bytes_per_version = options.bytes,
        .versions = version_count,
        .edited_bytes_per_version = options.edit_bytes,
        .logical_bytes = options.bytes * version_count,
        .raw_bytes = options.bytes * version_count,
        .fixed_unique_payload_bytes = totalPayloadBytes(&fixed_seen),
        .gear_unique_payload_bytes = totalPayloadBytes(&gear_seen),
        .prefix_delta_bytes = delta_bytes,
        .wire_delta_bytes = wire_bytes,
        .prefix_delta_encode_ns = delta_ns,
        .wire_delta_encode_ns = wire_ns,
        .all_reconstructed = true,
    }, .{});
    defer allocator.free(json);
    try std.Io.File.stdout().writeStreamingAll(init.io, json);
    try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
}
