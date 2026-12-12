//! Pure application path manifest helpers. Logical names only; never join a
//! logical name onto a filesystem root or scan/delete any source tree.
const std=@import("std");
const ids=@import("../core/ids.zig");
const A=std.mem.Allocator;
const Sha=std.crypto.hash.sha2.Sha256;
pub const max_entries=4096;
pub const max_path_bytes=1024;
pub const max_manifest_bytes=8*1024*1024;
pub const Entry=struct{path:[]const u8,blob:ids.BlobId,size:u64};
pub const Manifest=struct{
    entries:[]Entry,
    pub fn deinit(self:*Manifest,a:A)void{for(self.entries)|entry|a.free(entry.path);a.free(self.entries);self.*=undefined;}
};
/// Case-sensitive UTF-8 logical paths with '/' delimiters, no traversal,
/// empty components, control bytes, backslash, drive prefix or NUL.
/// This is not a filesystem sandbox or a Windows filename validator.
pub fn validatePath(path:[]const u8)!void{
    if(path.len==0 or path.len>max_path_bytes or !std.unicode.utf8ValidateSlice(path))return error.InvalidLogicalPath;
    var parts=std.mem.splitScalar(u8,path,'/');
    while(parts.next())|part|{
        if(part.len==0 or std.mem.eql(u8,part,".") or std.mem.eql(u8,part,".."))return error.InvalidLogicalPath;
        for(part)|c|if(c<32 or c==127 or c==92 or c==':')return error.InvalidLogicalPath;
    }
}
pub fn keyForPath(path:[]const u8)![69]u8{
    try validatePath(path);
    var h=Sha.init(.{});h.update("KokoB/app-path/v1/");h.update(path);
    var digest:[32]u8=undefined;h.final(&digest);
    var out:[69]u8=undefined;@memcpy(out[0..5],"path-");@memcpy(out[5..],&std.fmt.bytesToHex(digest,.lower));return out;
}
fn less(_:void,x:Entry,y:Entry)bool{return std.mem.order(u8,x.path,y.path)==.lt;}
/// Canonical application-level KOTM v1: sorted logical paths + digest + size,
/// SHA-256 footer. It is ordinary blob payload, not a new storage format.
pub fn encode(a:A,entries:[]const Entry)![]u8{
    if(entries.len>max_entries)return error.TreeManifestLimit;
    const sorted=try a.dupe(Entry,entries);defer a.free(sorted);
    std.mem.sort(Entry,sorted,{},less);
    var total:usize=12+32;
    for(sorted,0..)|entry,i|{
        try validatePath(entry.path);
        if(i!=0 and std.mem.eql(u8,sorted[i-1].path,entry.path))return error.DuplicateLogicalPath;
        if(entry.size>1024*1024*1024)return error.TreeManifestLimit;
        total+=42+entry.path.len;
        if(total>max_manifest_bytes)return error.TreeManifestLimit;
    }
    const bytes=try a.alloc(u8,total);
    @memcpy(bytes[0..8],"KOTM\x01\x00\x00\x00");
    std.mem.writeInt(u32,bytes[8..12],@intCast(sorted.len),.little);
    var pos:usize=12;
    for(sorted)|entry|{
        std.mem.writeInt(u16,bytes[pos..][0..2],@intCast(entry.path.len),.little);pos+=2;
        @memcpy(bytes[pos..][0..entry.path.len],entry.path);pos+=entry.path.len;
        @memcpy(bytes[pos..][0..32],&entry.blob.sha256);pos+=32;
        std.mem.writeInt(u64,bytes[pos..][0..8],entry.size,.little);pos+=8;
    }
    Sha.hash(bytes[0..pos],bytes[pos..][0..32],.{});return bytes;
}
pub fn decode(a:A,bytes:[]const u8)!Manifest{
    if(bytes.len<44 or bytes.len>max_manifest_bytes or !std.mem.eql(u8,bytes[0..8],"KOTM\x01\x00\x00\x00"))return error.InvalidTreeManifest;
    var digest:[32]u8=undefined;const end=bytes.len-32;Sha.hash(bytes[0..end],&digest,.{});
    if(!std.mem.eql(u8,&digest,bytes[end..]))return error.InvalidTreeManifest;
    const count=std.mem.readInt(u32,bytes[8..12],.little);
    if(count>max_entries or count>(end-12)/43)return error.TreeManifestLimit;
    const rows=try a.alloc(Entry,count);errdefer a.free(rows);
    var done:usize=0;errdefer for(rows[0..done])|row|a.free(row.path);
    var pos:usize=12;
    while(done<rows.len){
        if(end-pos<42)return error.InvalidTreeManifest;
        const len=std.mem.readInt(u16,bytes[pos..][0..2],.little);pos+=2;
        if(len>end-pos-40)return error.InvalidTreeManifest;
        const path=bytes[pos..][0..len];pos+=len;try validatePath(path);
        if(done>0 and std.mem.order(u8,rows[done-1].path,path)!=.lt)return error.InvalidTreeManifest;
        const blob:ids.BlobId=.{.sha256=bytes[pos..][0..32].*};pos+=32;
        const size=std.mem.readInt(u64,bytes[pos..][0..8],.little);pos+=8;
        if(size>1024*1024*1024)return error.TreeManifestLimit;
        rows[done]=.{.path=try a.dupe(u8,path),.blob=blob,.size=size};done+=1;
    }
    if(pos!=end)return error.InvalidTreeManifest;
    return .{.entries=rows};
}
test "canonical tree manifest round trip and traversal rejection"{
    const a=std.testing.allocator;
    const x:Entry=.{.path="src/main.zig",.blob=.{.sha256=@splat(1)},.size=3};
    const y:Entry=.{.path="data/a.json",.blob=.{.sha256=@splat(2)},.size=4};
    const one=try encode(a,&.{x,y});defer a.free(one);
    const two=try encode(a,&.{y,x});defer a.free(two);
    try std.testing.expectEqualSlices(u8,one,two);
    var manifest=try decode(a,one);defer manifest.deinit(a);
    try std.testing.expectEqualStrings(y.path,manifest.entries[0].path);
    try std.testing.expectError(error.DuplicateLogicalPath,encode(a,&.{x,x}));
    for([_][]const u8{"../x","a//b","/x","a/./b","C:/x","a\\b"})|bad|try std.testing.expectError(error.InvalidLogicalPath,keyForPath(bad));
    one[12]^=1;try std.testing.expectError(error.InvalidTreeManifest,decode(a,one));
}
