const std = @import("std");
extern fn bstate_stage(source: c_int, stage: c_int, limit: u64) c_int;
extern "c" fn pread(c_int, [*]u8, usize, i64) isize;

pub const max_bytes: u64 = 1024 * 1024 * 1024;
pub const Digest = [32]u8;

pub fn digest(fd: c_int) !Digest {
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    var buf: [65536]u8 = undefined;
    var offset: u64 = 0;
    while (true) {
        const n = pread(fd, &buf, buf.len, @intCast(offset));
        if (n < 0) return error.ReadFailed;
        if (n == 0) break;
        const count: usize = @intCast(n);
        offset += count;
        if (offset > max_bytes) return error.CaptureTooLarge;
        hash.update(buf[0..count]);
    }
    return hash.finalResult();
}

/// Both descriptors remain owned by caller. Stage must be private and empty.
pub fn capture(source: c_int, stage: c_int) !Digest {
    if (bstate_stage(source, stage, max_bytes) != 0) return error.StageFailed;
    const expected = try digest(stage);
    try verify(source, expected);
    return expected;
}

pub fn verify(source: c_int, expected: Digest) !void {
    const actual = try digest(source);
    if (!std.mem.eql(u8, &actual, &expected)) return error.SourceChanged;
}
