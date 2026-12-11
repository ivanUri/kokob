const std = @import("std");
const builtin = @import("builtin");

/// Synchronize directory metadata after create/rename operations.
/// POSIX libc is used because Zig 0.17's generic std.Io directory API has no
/// directory-fsync operation. Windows currently reports unsupported rather
/// than silently claiming power-loss durability.
pub const SyncError = error{ OutOfMemory, DirectoryOpenFailed, DirectorySyncFailed, DirectorySyncUnsupported };

pub fn directorySyncSupported() bool {
    return builtin.os.tag == .linux or builtin.os.tag == .macos or builtin.os.tag == .freebsd;
}

pub fn syncDirectory(allocator: std.mem.Allocator, path: []const u8) SyncError!void {
    if (builtin.os.tag == .linux or builtin.os.tag == .macos or builtin.os.tag == .freebsd) {
        const zpath = try allocator.allocSentinel(u8, path.len, 0);
        defer allocator.free(zpath);
        @memcpy(zpath, path);
        const fd = c_open(zpath, 0);
        if (fd < 0) return error.DirectoryOpenFailed;
        defer _ = c_close(fd);
        if (c_fsync(fd) != 0) return error.DirectorySyncFailed;
    } else {
        return error.DirectorySyncUnsupported;
    }
}

pub fn syncParentDirectory(allocator: std.mem.Allocator, path: []const u8) SyncError!void {
    const index = std.mem.lastIndexOfScalar(u8, path, '/') orelse return syncDirectory(allocator, ".");
    const parent = if (index == 0) path[0..1] else path[0..index];
    return syncDirectory(allocator, parent);
}

extern "c" fn open(path: [*:0]const u8, flags: c_int) c_int;
extern "c" fn fsync(fd: c_int) c_int;
extern "c" fn close(fd: c_int) c_int;

fn c_open(path: [*:0]const u8, flags: c_int) c_int {
    return open(path, flags);
}
fn c_fsync(fd: c_int) c_int {
    return fsync(fd);
}
fn c_close(fd: c_int) c_int {
    return close(fd);
}


test "directory fsync is explicit on supported POSIX targets" {
    const platform = @import("builtin");
    if (platform.os.tag == .linux or platform.os.tag == .macos or platform.os.tag == .freebsd) {
        try syncDirectory(std.testing.allocator, ".");
    } else {
        try std.testing.expectError(error.DirectorySyncUnsupported, syncDirectory(std.testing.allocator, "."));
    }
}
