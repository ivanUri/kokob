//! Offline, bounded format inspection. No store is opened or changed.
const std=@import("std");
const format=@import("../core/format.zig");
const cp=@import("checkpoint.zig");
const ci=@import("checkpoint_image.zig");
const vc=@import("version_checkpoint.zig");
const vs=@import("version_state.zig");
const bm=@import("blob_manifest.zig").Manifest;
const pack=@import("pack.zig");
const objects=@import("object_store.zig");
const compression=@import("compression.zig");
const A=std.mem.Allocator;
pub const max_file_bytes=64*1024*1024;
pub const capabilities=.{.wal_version=2,.checkpoint_version=1,.catalog_image_versions=[_]u8{1,2},.manifest_versions=[_]u8{1,2},.pack_record_versions=[_]u8{1,2},.sealed_pack_version=1,.journal_version=1,.shadow_version=1,.zstd_linked=@import("build_options").zstd,.default_version_recovery="wal"};
pub const Report=struct{kind:[]const u8,version:u16,bytes:usize,records:u64=0,logical_bytes:u64=0,requires_zstd:bool=false,content_verified:bool=false};
pub fn inspect(a:A,bytes:[]const u8)!Report{
    if(bytes.len<4 or bytes.len>max_file_bytes)return error.InvalidFormatSize;
    const magic=bytes[0..4];
    if(std.mem.eql(u8,magic,"KOBR")){
        const h=try format.decodeHeader(bytes);
        var sequence=h.sequence;var previous=h.previous_digest;var pos:usize=0;var count:u64=0;
        while(pos<bytes.len){
            const frame=try format.decodeFrame(bytes[pos..],sequence,previous);
            pos+=frame.encoded_length;count+=1;previous=frame.digest;
            if(pos<bytes.len)sequence=std.math.add(u64,sequence,1) catch return error.SequenceMismatch;
        }
        return .{.kind="wal_segment",.version=2,.bytes=bytes.len,.records=count};
    }
    if(std.mem.eql(u8,magic,"KOBP")){_=try cp.decode(bytes);return .{.kind="wal_checkpoint",.version=1,.bytes=bytes.len};}
    if(std.mem.eql(u8,magic,"KOCI")){
        const image=try ci.decode(bytes);
        var catalog=try @import("catalog.zig").Catalog.decode(a,image.state);defer catalog.deinit();
        if(image.registry)|data|{var registry=try @import("snapshot_registry.zig").Registry.decode(a,data);defer registry.deinit();}
        return .{.kind="catalog_image",.version=std.mem.readInt(u16,bytes[4..6],.little),.bytes=bytes.len};
    }
    if(std.mem.eql(u8,magic,"KOVJ")){
        var state=try vs.State.decode(a,bytes);defer state.deinit();
        return .{.kind="version_journal",.version=1,.bytes=bytes.len,.records=state.events.items.len};
    }
    if(std.mem.eql(u8,magic,"KOVC")){
        const image=try vc.decode(bytes);
        var state=try vs.State.decode(a,image.journal);defer state.deinit();
        return .{.kind="version_shadow",.version=1,.bytes=bytes.len,.records=state.events.items.len};
    }
    if(std.mem.eql(u8,magic,"KOBM")){
        const manifest=try bm.decode(a,bytes);defer a.free(manifest.entries);
        return .{.kind="blob_manifest",.version=bytes[4],.bytes=bytes.len,.records=manifest.entries.len,.logical_bytes=manifest.size};
    }
    if(std.mem.eql(u8,magic,"KOPS") or std.mem.eql(u8,magic,"KOPK")){
        if(bytes.len>@import("chunk_store.zig").max_pack_bytes)return error.InvalidFormatSize;
        const bounds=try pack.bounds(bytes);var pos=bounds.start;
        var report:Report=.{.kind=if(bounds.start==0)"legacy_pack" else "sealed_pack",.version=if(bounds.start==0)bytes[4] else 1,.bytes=bytes.len,.content_verified=true};
        while(pos<bounds.end){
            const h=try pack.parseHeader(bytes[pos..bounds.end]);
            if(h.stored>bounds.end-pos-h.size)return error.TornPackRecord;
            if(h.codec==.zstd)report.requires_zstd=true;
            if(h.codec==.zstd and compression.version()==null){report.content_verified=false;}else{
                const decoded=try pack.decodeOwned(a,bytes[0..bounds.end],pos);a.free(decoded);
            }
            report.records+=1;report.logical_bytes+=h.logical;pos+=h.size+h.stored;
        }
        return report;
    }
    return error.UnknownStorageFormat;
}
fn readBounded(a:A,io:std.Io,file:std.Io.File,max:usize)![]u8{
    const size=(try file.stat(io)).size;
    if(size>max)return error.InvalidFormatSize;
    const bytes=try a.alloc(u8,@intCast(size));errdefer a.free(bytes);
    if(try file.readPositionalAll(io,bytes,0)!=bytes.len or (try file.stat(io)).size!=size)return error.SourceChanged;
    return bytes;
}
pub fn inspectFile(a:A,io:std.Io,path:[]const u8)!Report{
    const file=try std.Io.Dir.cwd().openFile(io,path,.{.allow_directory=false,.follow_symlinks=false});defer file.close(io);
    const bytes=try readBounded(a,io,file,max_file_bytes);defer a.free(bytes);
    return inspect(a,bytes);
}
pub const BundleReport=struct{events:usize,unique_blobs:usize,logical_bytes:u64};
pub fn inspectBundle(a:A,io:std.Io,path:[]const u8)!BundleReport{
    var dir=try std.Io.Dir.cwd().openDir(io,path,.{.follow_symlinks=false});defer dir.close(io);
    const file=try dir.openFile(io,"versions.kovj",.{.allow_directory=false,.follow_symlinks=false});defer file.close(io);
    const bytes=try readBounded(a,io,file,vs.max_journal_bytes+44);defer a.free(bytes);
    var state=try vs.State.decode(a,bytes);defer state.deinit();
    var seen=std.AutoHashMap([32]u8,void).init(a);defer seen.deinit();
    var revs=state.revisions.valueIterator();
    while(revs.next())|rev|if(rev.blob)|blob|{try seen.put(blob.sha256,{});};
    var pins=state.pins.keyIterator();while(pins.next())|id|try seen.put(id.*,{});
    var report:BundleReport=.{.events=state.events.items.len,.unique_blobs=seen.count(),.logical_bytes=0};
    var it=seen.keyIterator();
    while(it.next())|id|{
        const hex=std.fmt.bytesToHex(id.*,.lower);
        const name=try a.print("{s}.blob",.{&hex});defer a.free(name);
        const blob=try dir.openFile(io,name,.{.allow_directory=false,.follow_symlinks=false});defer blob.close(io);
        const size=(try blob.stat(io)).size;
        try objects.verifyFile(io,blob,&hex);
        if((try blob.stat(io)).size!=size)return error.SourceChanged;
        report.logical_bytes+=size;
    }
    return report;
}
test "format inspection rejects unknown and truncated inputs"{
    const a=std.testing.allocator;
    try std.testing.expectError(error.UnknownStorageFormat,inspect(a,"NOPE"));
    try std.testing.expectError(error.InvalidFormatSize,inspect(a,"KOB"));
    var data=cp.encode(.{.generation=1,.last_sequence=0,.committed_transactions=0,.committed_operations=0,.log_digest=@splat(0)});
    try std.testing.expectEqualStrings("wal_checkpoint",(try inspect(a,&data)).kind);
    data[4]=99;try std.testing.expectError(error.UnsupportedCheckpointVersion,inspect(a,&data));
    var state=vs.State.init(a);defer state.deinit();
    const bytes=try state.encode();defer a.free(bytes);
    try std.testing.expectEqualStrings("version_journal",(try inspect(a,bytes)).kind);
    bytes[12]^=1;try std.testing.expectError(error.InvalidVersionJournal,inspect(a,bytes));
}
