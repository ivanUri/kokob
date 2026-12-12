//! Portable C ABI v1: stateless identity helpers only. No hidden I/O runtime.
const std = @import("std");
const ids = @import("core/ids.zig");
const ev = @import("storage/version_event.zig");
const key = @import("core/key.zig");
const ok: c_int = 0;
const invalid_argument: c_int = 1;
const invalid_id: c_int = 2;
export fn kokob_abi_version() u32 { return 1; }
/// Additive identity helpers, bit 0 = original hash/IDs, bit 1 = new helpers.
/// No storage I/O capabilities are advertised.
export fn kokob_abi_features() u64 { return 3; }
export fn kokob_abi_compatible(major:u32,required:u64)c_int{
    return if(major==1 and (required & ~@as(u64,3))==0) ok else 3;
}
export fn kokob_status_name(status:c_int)[*:0]const u8{
    return switch(status){0=>"OK",1=>"INVALID_ARGUMENT",2=>"INVALID_ID",3=>"UNSUPPORTED_ABI",else=>"UNKNOWN_STATUS"};
}
export fn kokob_id_format(data:?[*]const u8,len:usize,out:?[*]u8,capacity:usize)c_int{
    const input=data orelse return invalid_argument;
    const output=out orelse return invalid_argument;
    if((len!=16 and len!=32) or capacity<len*2)return invalid_argument;
    var buffer:[64]u8=undefined;
    const alphabet="0123456789abcdef";
    for(input[0..len],0..)|b,i|{buffer[i*2]=alphabet[b>>4];buffer[i*2+1]=alphabet[b&15];}
    @memcpy(output[0..len*2],buffer[0..len*2]);return ok;
}
export fn kokob_snapshot_id(namespace:?*const [16]u8,name:?[*]const u8,len:usize,out:?*[16]u8)c_int{
    const target=out orelse return invalid_argument;
    const ns=namespace orelse return invalid_argument;
    const ptr=name orelse return invalid_argument;
    if(len==0 or len>180 or !key.isSafeName(ptr[0..len]))return invalid_argument;
    target.*=ev.snapshotId(.{.bytes=ns.*},ptr[0..len]).bytes;return ok;
}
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

test "ABI golden identities and feature negotiation"{
    var ns:[16]u8=undefined;var obj:[16]u8=undefined;var snap:[16]u8=undefined;var hex:[32]u8=undefined;
    try std.testing.expectEqual(ok,kokob_namespace_id("project",7,&ns));
    try std.testing.expectEqual(ok,kokob_id_format(&ns,16,&hex,32));
    try std.testing.expectEqualStrings("b570d5e2c85d7202261c18c9a2ce3e02",&hex);
    try std.testing.expectEqual(ok,kokob_object_id(&ns,"item",4,&obj));
    try std.testing.expectEqualStrings("bdf42f749d24ee2833c9baef252be090",&std.fmt.bytesToHex(obj,.lower));
    try std.testing.expectEqual(ok,kokob_snapshot_id(&ns,"baseline",8,&snap));
    try std.testing.expectEqualStrings("918b26c42853e644ab60d0dd66dd7344",&std.fmt.bytesToHex(snap,.lower));
    try std.testing.expectEqual(ok,kokob_abi_compatible(1,3));
    try std.testing.expectEqual(@as(c_int,3),kokob_abi_compatible(1,4));
    try std.testing.expectEqual(@as(c_int,3),kokob_abi_compatible(2,0));
    const previous=hex;
    try std.testing.expectEqual(invalid_argument,kokob_id_format(&ns,16,&hex,31));
    try std.testing.expectEqualSlices(u8,&previous,&hex);
}
