//! Portable C ABI v1: stateless identity helpers only. No hidden I/O runtime.
const std = @import("std");
const ids = @import("core/ids.zig");
const ev = @import("storage/version_event.zig");
const key = @import("core/key.zig");
const ok: c_int = 0;
const invalid_argument: c_int = 1;
const invalid_id: c_int = 2;
export fn kokob_abi_version() u32 { return 1; }
export fn kokob_sha256(data: ?[*]const u8, len: usize, out: ?*[32]u8) c_int {
    const target = out orelse return invalid_argument;
    if (len > 1024*1024*1024) return invalid_argument;
    const bytes: []const u8 = if (len == 0) "" else (data orelse return invalid_argument)[0..len];
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    target.* = digest;
    return ok;
}
export fn kokob_blob_id_parse(text: ?[*]const u8, len: usize, out: ?*[32]u8) c_int {
    const target = out orelse return invalid_argument;
    const ptr = text orelse return invalid_argument;
    if (len != 64) return invalid_id;
    const blob = ids.BlobId.fromHex(ptr[0..len]) catch return invalid_id;
    target.* = blob.sha256;
    return ok;
}
export fn kokob_namespace_id(name: ?[*]const u8, len: usize, out: ?*[16]u8) c_int {
    const target = out orelse return invalid_argument;
    const ptr = name orelse return invalid_argument;
    if (len == 0 or len > 180 or !key.isSafeName(ptr[0..len])) return invalid_argument;
    target.* = ev.namespaceId(ptr[0..len]).bytes;
    return ok;
}
export fn kokob_object_id(namespace: ?*const [16]u8, name: ?[*]const u8, len: usize, out: ?*[16]u8) c_int {
    const target = out orelse return invalid_argument;
    const ns = namespace orelse return invalid_argument;
    const ptr = name orelse return invalid_argument;
    if (len == 0 or len > 180 or !key.isSafeName(ptr[0..len])) return invalid_argument;
    target.* = ev.objectId(.{ .bytes = ns.* }, ptr[0..len]).bytes;
    return ok;
}
test "C ABI checks arguments and agrees with Zig identities" {
    var digest: [32]u8 = undefined;
    try std.testing.expectEqual(ok, kokob_sha256(null, 0, &digest));
    try std.testing.expectEqualSlices(u8, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", &std.fmt.bytesToHex(digest, .lower));
    try std.testing.expectEqual(invalid_argument, kokob_sha256(null, 1, &digest));
    try std.testing.expectEqual(invalid_id, kokob_blob_id_parse("zz", 2, &digest));
    var ns: [16]u8 = undefined;
    try std.testing.expectEqual(ok, kokob_namespace_id("project", 7, &ns));
    try std.testing.expectEqual(ev.namespaceId("project").bytes, ns);
    var obj: [16]u8 = undefined;
    try std.testing.expectEqual(ok, kokob_object_id(&ns, "item", 4, &obj));
    try std.testing.expectEqual(ev.objectId(.{ .bytes = ns }, "item").bytes, obj);
}
