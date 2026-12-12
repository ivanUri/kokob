const std = @import("std");
const staging = @import("staging.zig");
const pipeline = @import("pipeline.zig");
const runtime = @import("runtime.zig");

extern "c" fn pwrite(c_int, [*]const u8, usize, i64) isize;
extern "c" fn ftruncate(c_int, i64) c_int;
extern "c" fn fsync(c_int) c_int;

pub const Action = union(enum) {
    write: struct { bytes: []const u8, offset: i64 },
    truncate: i64,
};

pub const Backend = struct {
    fd: c_int,
    expected: staging.Digest,
    action: Action,
    fenced: *bool,
    written: usize = 0,

    pub fn verifyBefore(self: *Backend, hex: []const u8) !void {
        const expected_hex = std.fmt.bytesToHex(self.expected, .lower);
        if (!std.mem.eql(u8, hex, &expected_hex)) return error.InvalidDigest;
        try staging.verify(self.fd, self.expected);
    }

    pub fn apply(self: *Backend) !void {
        switch (self.action) {
            .write => |w| {
                if (w.offset < 0 or w.bytes.len > 1024 * 1024 or @as(u64, @intCast(w.offset)) > staging.max_bytes - w.bytes.len) return error.InvalidWrite;
                const n = pwrite(self.fd, w.bytes.ptr, w.bytes.len, w.offset);
                if (n < 0) return error.WriteFailed;
                self.written = @intCast(n);
                if (self.written != w.bytes.len) return error.PartialWrite;
            },
            .truncate => |size| {
                if (size < 0 or @as(u64, @intCast(size)) > staging.max_bytes or ftruncate(self.fd, size) != 0) return error.TruncateFailed;
            },
        }
    }

    pub fn sync(self: *Backend) !void {
        if (fsync(self.fd) != 0) return error.SyncFailed;
    }

    pub fn afterDigest(self: *Backend) !staging.Digest {
        return staging.digest(self.fd);
    }

    pub fn fence(self: *Backend) void {
        self.fenced.* = true;
    }
};

/// Stage path must name the same private file as stage_fd. Caller owns all
/// descriptors and serializes callbacks. No direct backing writes permitted.
pub fn execute(a: std.mem.Allocator, rt: *runtime.Runtime, journal_fd: c_int,
    id: []const u8, key: []const u8, stage_path: []const u8, stage_fd: c_int,
    source_fd: c_int, action: Action, fenced: *bool) !usize {
    if (fenced.*) return error.RuntimeFenced;
    const expected = try staging.capture(source_fd, stage_fd);
    const hex = std.fmt.bytesToHex(expected, .lower);
    var backend: Backend = .{ .fd = source_fd, .expected = expected, .action = action, .fenced = fenced };
    try pipeline.execute(a, rt, journal_fd, id, key, stage_path, &hex,
        switch (action) { .write => .write, .truncate => .truncate }, &backend);
    return backend.written;
}
