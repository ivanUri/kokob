const std = @import("std");
const delta = @import("delta.zig");
const A = std.mem.Allocator;
const max = delta.max_bytes;
const header = 72;
const block = 32;
fn number(out: *std.ArrayList(u8), a: A, n: usize) !void {
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32,&bytes,@intCast(n),.little);
    try out.appendSlice(a,&bytes);
}
fn read(bytes: []const u8, pos: *usize) !usize {
    if (bytes.len-pos.* < 4) return error.Truncated;
    const n = std.mem.readInt(u32,bytes[pos.*..][0..4],.little);
    pos.* += 4;
    return n;
}
fn literal(out: *std.ArrayList(u8), a: A, bytes: []const u8) !void {
    if (bytes.len == 0) return;
    try out.append(a,0);
    try number(out,a,bytes.len);
    try out.appendSlice(a,bytes);
}
/// Experimental KOD1: magic, base digest, target digest, target length,
/// then literal(0,len,bytes) or copy(1,offset,len). No persistent format commitment.
pub fn encode(a: A, base: []const u8, target: []const u8) ![]u8 {
    if (base.len > max or target.len > max) return error.DeltaLimit;
    var index = std.AutoHashMap(u64,usize).init(a);
    defer index.deinit();
    var b: usize = 0;
    while (b+block <= base.len) : (b += block) {
        const h = std.hash.Wyhash.hash(0,base[b..][0..block]);
        const entry = try index.getOrPut(h);
        if (!entry.found_existing) entry.value_ptr.* = b;
    }
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    try out.appendSlice(a,"KOD1");
    try out.appendSlice(a,&delta.digest(base));
    try out.appendSlice(a,&delta.digest(target));
    try number(&out,a,target.len);
    var pos: usize = 0;
    var pending: usize = 0;
    while (pos+block <= target.len) {
        const h = std.hash.Wyhash.hash(0,target[pos..][0..block]);
        if (index.get(h)) |off| {
            if (std.mem.eql(u8,base[off..][0..block],target[pos..][0..block])) {
                var len: usize = block;
                while (off+len < base.len and pos+len < target.len and base[off+len] == target[pos+len]) : (len += 1) {}
                try literal(&out,a,target[pending..pos]);
                try out.append(a,1);
                try number(&out,a,off);
                try number(&out,a,len);
                pos += len;
                pending = pos;
                continue;
            }
        }
        pos += 1;
    }
    try literal(&out,a,target[pending..]);
    return out.toOwnedSlice(a);
}
pub fn decode(a: A, base: []const u8, wire: []const u8) ![]u8 {
    if (base.len > max or wire.len > 2*max+header+5) return error.DeltaLimit;
    if (wire.len < header or !std.mem.eql(u8,wire[0..4],"KOD1")) return error.InvalidFormat;
    if (!std.mem.eql(u8,wire[4..36],&delta.digest(base))) return error.InvalidBase;
    var pos: usize = 68;
    const size = try read(wire,&pos);
    if (size > max) return error.DeltaLimit;
    const out = try a.alloc(u8,size);
    errdefer a.free(out);
    var written: usize = 0;
    while (pos < wire.len) {
        const op = wire[pos]; pos += 1;
        switch (op) {
            0 => {
                const len = try read(wire,&pos);
                if (len == 0 or len > size-written or len > wire.len-pos) return error.InvalidInstruction;
                @memcpy(out[written..][0..len],wire[pos..][0..len]);
                pos += len; written += len;
            },
            1 => {
                const off = try read(wire,&pos);
                const len = try read(wire,&pos);
                if (len == 0 or off > base.len or len > base.len-off or len > size-written) return error.InvalidInstruction;
                @memcpy(out[written..][0..len],base[off..][0..len]);
                written += len;
            },
            else => return error.InvalidInstruction,
        }
    }
    if (written != size or !std.mem.eql(u8,wire[36..68],&delta.digest(out))) return error.InvalidTarget;
    return out;
}
test "multiple edits and insertion reconstruct with bounded wire" {
    const a = std.testing.allocator;
    var base: [384]u8 = undefined;
    @memset(base[0..128], 'a');
    @memset(base[128..256], 'b');
    @memset(base[256..384], 'c');
    var target: [394]u8 = undefined;
    @memset(target[0..128], 'a');
    @memcpy(target[128..134], "insert");
    @memset(target[134..262], 'b');
    @memcpy(target[262..266], "edit");
    @memset(target[266..394], 'c');
    const wire = try encode(a,&base,&target); defer a.free(wire);
    const out = try decode(a,&base,wire); defer a.free(out);
    try std.testing.expectEqualStrings(&target,out);
    try std.testing.expect(wire.len < target.len);
    try std.testing.expectError(error.InvalidBase,decode(a,"wrong",wire));
    try std.testing.expectError(error.Truncated,decode(a,&base,wire[0..header+1]));
}
