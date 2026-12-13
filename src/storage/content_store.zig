const std = @import("std");
const chunker = @import("chunker.zig");
const manifest_mod = @import("blob_manifest.zig");
const ChunkStore = @import("chunk_store.zig").Store;
const ids = @import("../core/ids.zig");
const compression = @import("compression.zig");
const crash = @import("crash_hook.zig");
const durability = @import("durability.zig");

pub const Store = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    root: []const u8,
    chunks: ChunkStore,
    ingested_logical_bytes:u64=0,
    published_manifest_bytes:u64=0,

    pub fn open(a: std.mem.Allocator, io: std.Io, root: []const u8) !Store {
        var chunks = try ChunkStore.open(a, io, root);
        errdefer chunks.deinit();
        const dir = try std.fmt.allocPrint(a, "{s}/manifests", .{root});
        defer a.free(dir);
        try std.Io.Dir.cwd().createDirPath(io, dir);
        durability.syncParentDirectory(a, dir) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
        var check = try std.Io.Dir.cwd().openDir(io, dir, .{ .follow_symlinks = false });
        check.close(io);
        return .{ .allocator = a, .io = io, .root = root, .chunks = chunks };
    }

    pub fn openReadOnly(a: std.mem.Allocator, io: std.Io, root: []const u8) !Store {
        return .{ .allocator = a, .io = io, .root = root, .chunks = try ChunkStore.openReadOnly(a, io, root) };
    }

    pub fn deinit(self: *Store) void { self.chunks.deinit(); }

    pub fn manifestPath(self: *const Store, digest: [32]u8) ![]u8 {
        const hex = std.fmt.bytesToHex(digest, .lower);
        return std.fmt.allocPrint(self.allocator, "{s}/manifests/{s}.kobm", .{ self.root, &hex });
    }

    /// A caller owns this writer until deinit. Aborted writes before finish
    /// never publish a manifest. A failed finish can leave an orphan manifest
    /// if publication took effect before a durability error was reported.
    /// Already durable chunks are retained as potential orphans.
    pub const Writer = struct {
        store: *Store,
        allocator: std.mem.Allocator,
        cutter: chunker.Chunker,
        batch: ChunkStore.Batch,
        buffer: []u8,
        used: usize = 0,
        size: u64 = 0,
        entries: std.ArrayList(manifest_mod.Entry) = .empty,
        hasher: std.crypto.hash.sha2.Sha256 = std.crypto.hash.sha2.Sha256.init(.{}),
        closed: bool = false,

        pub fn deinit(self: *Writer) void {
            self.batch.deinit();
            self.entries.deinit(self.allocator);
            self.allocator.free(self.buffer);
            self.* = undefined;
        }

        pub fn abort(self: *Writer) void { self.closed = true; self.batch.cancel(); }

        fn flush(self: *Writer) !void {
            if (self.used == 0) return;
            if (self.entries.items.len >= manifest_mod.max_entries) return error.ManifestLimit;
            try self.entries.ensureUnusedCapacity(self.store.allocator, 1);
            const id = try self.batch.put(self.buffer[0..self.used]);
            self.entries.appendAssumeCapacity(.{ .digest = id, .length = @intCast(self.used) });
            self.used = 0;
        }

        pub fn write(self: *Writer, data: []const u8) !void {
            if (self.closed) return error.WriterClosed;
            errdefer self.abort();
            if (data.len > manifest_mod.max_blob_bytes - self.size) return error.ManifestLimit;
            self.hasher.update(data);
            self.size += data.len;
            for (data) |byte| {
                self.buffer[self.used] = byte;
                self.used += 1;
                if (self.cutter.push(byte) != null) try self.flush();
            }
        }

        pub fn finish(self: *Writer) ![32]u8 {
            if (self.closed) return error.WriterClosed;
            self.closed = true;
            errdefer self.batch.cancel();
            if (self.cutter.finish() != null) try self.flush();
            var digest: [32]u8 = undefined;
            self.hasher.final(&digest);
            const manifest: manifest_mod.Manifest = .{
                .digest = digest, .size = self.size,
                .algorithm = self.cutter.config.algorithm, .entries = self.entries.items, .config = self.cutter.config,
            };
            try self.batch.finish();
            try self.store.publishManifest(manifest);
            // A successful standalone put must also make newly created
            // pack/manifest directory entries durable in the store root.
            try self.store.syncPublicationDirectories();
            crash.hit("content_root_synced");
            self.store.ingested_logical_bytes +|= self.size;
            return digest;
        }
    };

    pub fn beginWrite(self: *Store, config: chunker.Config) !Writer {
        return self.beginWriteWithCompression(config, null);
    }

    pub fn beginWriteWithCompression(self: *Store, config: chunker.Config, policy: ?compression.Policy) !Writer {
        const cutter = try chunker.Chunker.init(config);
        const buffer = try self.allocator.alloc(u8, config.max);
        errdefer self.allocator.free(buffer);
        const batch = try self.chunks.beginBatch(policy);
        return .{ .store = self, .allocator = self.allocator, .cutter = cutter, .buffer = buffer, .batch = batch };
    }

    pub fn put(self: *Store, data: []const u8, config: chunker.Config) ![32]u8 {
        var writer = try self.beginWrite(config);
        defer writer.deinit();
        try writer.write(data);
        return writer.finish();
    }

    pub fn putFile(self: *Store, input_path: []const u8, config: chunker.Config) ![32]u8 {
        return self.putFileWithCompression(input_path, config, null);
    }

    pub fn putFileWithCompression(self: *Store, input_path: []const u8, config: chunker.Config, policy: ?compression.Policy) ![32]u8 {
        const file = try std.Io.Dir.cwd().openFile(self.io, input_path, .{ .allow_directory = false });
        defer file.close(self.io);
        return self.putHandle(file, config, policy);
    }

    pub fn putHandle(self: *Store, file: std.Io.File, config: chunker.Config, policy: ?compression.Policy) ![32]u8 {
        const size = (try file.stat(self.io)).size;
        if (size > manifest_mod.max_blob_bytes) return error.ManifestLimit;
        var writer = try self.beginWriteWithCompression(config, policy);
        defer writer.deinit();
        var buffer: [64 * 1024]u8 = undefined;
        var offset: u64 = 0;
        while (offset < size) {
            const count: usize = @intCast(@min(size - offset, buffer.len));
            if (try file.readPositionalAll(self.io, buffer[0..count], offset) != count) return error.SourceChanged;
            try writer.write(buffer[0..count]);
            offset += count;
        }
        if ((try file.stat(self.io)).size != size) return error.SourceChanged;
        // Match loose ingestion: reject same-size source changes detected
        // between the ingestion pass and an independent verification pass.
        var expected_hasher = writer.hasher;
        var expected: [32]u8 = undefined;
        expected_hasher.final(&expected);
        var actual_hasher = std.crypto.hash.sha2.Sha256.init(.{});
        offset = 0;
        while (offset < size) {
            const count: usize = @intCast(@min(size - offset, buffer.len));
            if (try file.readPositionalAll(self.io, buffer[0..count], offset) != count) return error.SourceChanged;
            actual_hasher.update(buffer[0..count]);
            offset += count;
        }
        var actual: [32]u8 = undefined;
        actual_hasher.final(&actual);
        if ((try file.stat(self.io)).size != size or !std.mem.eql(u8, &expected, &actual)) return error.SourceChanged;
        return writer.finish();
    }

    /// Multiple blobs share a sealed chunk batch. No manifest is published
    /// until every referenced chunk is durable. Failed calls may leave orphans.
    pub fn putFilesShared(self: *Store, paths: []const []const u8, config: chunker.Config, policy: ?compression.Policy) ![]ids.BlobId {
        if (paths.len == 0 or paths.len > 4096) return error.InvalidBatchOperationCount;
        try config.validate();
        const a = self.allocator;
        var batch = try self.chunks.beginBatch(policy);
        defer batch.deinit();
        const manifests = try a.alloc(manifest_mod.Manifest, paths.len);
        defer a.free(manifests);
        var prepared: usize = 0;
        defer for (manifests[0..prepared]) |m| a.free(m.entries);
        const result = try a.alloc(ids.BlobId, paths.len);
        errdefer a.free(result);
        var total_entries: usize = 0;
        for (paths, 0..) |path, i| {
            const m = try self.prepareShared(&batch, path, config, 262144 - total_entries);
            manifests[i] = m;
            prepared += 1;
            total_entries += m.entries.len;
            result[i] = .{ .sha256 = m.digest };
        }
        try batch.finish();
        for (manifests) |m| {
            try self.publishManifest(m);
            self.ingested_logical_bytes +|= m.size;
        }
        try self.syncPublicationDirectories();
        crash.hit("content_root_synced");
        return result;
    }

    fn prepareShared(self: *Store, batch: *ChunkStore.Batch, path: []const u8, config: chunker.Config, remaining_entries: usize) !manifest_mod.Manifest {
        const a = self.allocator;
        const file = try std.Io.Dir.cwd().openFile(self.io, path, .{ .allow_directory = false });
        defer file.close(self.io);
        const size = (try file.stat(self.io)).size;
        if (size > manifest_mod.max_blob_bytes) return error.ManifestLimit;
        var cutter = try chunker.Chunker.init(config);
        const chunk = try a.alloc(u8, config.max); defer a.free(chunk);
        var entries: std.ArrayList(manifest_mod.Entry) = .empty;
        defer entries.deinit(a);
        var hash = std.crypto.hash.sha2.Sha256.init(.{});
        var buffer: [64 * 1024]u8 = undefined;
        var offset: u64 = 0;
        var used: usize = 0;
        while (offset < size) {
            const n: usize = @intCast(@min(size-offset, buffer.len));
            if (try file.readPositionalAll(self.io, buffer[0..n], offset) != n) return error.SourceChanged;
            hash.update(buffer[0..n]);
            for (buffer[0..n]) |byte| {
                chunk[used] = byte;
                used += 1;
                if (cutter.push(byte) != null) {
                    if (entries.items.len >= @min(remaining_entries, manifest_mod.max_entries)) return error.ManifestLimit;
                    try entries.append(a, .{ .digest = try batch.put(chunk[0..used]), .length = @intCast(used) });
                    used = 0;
                }
            }
            offset += n;
        }
        if (used != 0) {
            if (entries.items.len >= @min(remaining_entries, manifest_mod.max_entries)) return error.ManifestLimit;
            try entries.append(a, .{ .digest = try batch.put(chunk[0..used]), .length = @intCast(used) });
        }
        var digest: [32]u8 = undefined;
        hash.final(&digest);
        var check = std.crypto.hash.sha2.Sha256.init(.{});
        offset = 0;
        while (offset < size) {
            const n: usize = @intCast(@min(size-offset, buffer.len));
            if (try file.readPositionalAll(self.io, buffer[0..n], offset) != n) return error.SourceChanged;
            check.update(buffer[0..n]);
            offset += n;
        }
        var actual: [32]u8 = undefined;
        check.final(&actual);
        if ((try file.stat(self.io)).size != size or !std.mem.eql(u8, &digest, &actual)) return error.SourceChanged;
        return .{ .digest = digest, .size = size, .algorithm = config.algorithm, .config = config, .entries = try entries.toOwnedSlice(a) };
    }

    pub fn putFileId(self: *Store, input_path: []const u8, config: chunker.Config, policy: ?compression.Policy) !ids.BlobId {
        return .{ .sha256 = try self.putFileWithCompression(input_path, config, policy) };
    }

    /// Files were synced before link. Re-establish directory durability before
    /// committing a previously published reference, including an orphan.
    pub fn syncPublicationDirectories(self: *Store) !void {
        for ([_][]const u8{ "packs", "manifests" }) |folder| {
            const path = try self.allocator.print("{s}/{s}", .{self.root, folder});
            defer self.allocator.free(path);
            durability.syncDirectory(self.allocator, path) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
        }
        durability.syncDirectory(self.allocator, self.root) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
    }

    pub fn verifyId(self: *Store, digest: ids.BlobId) !void { try self.verify(digest.sha256); }
    pub fn exportId(self: *Store, digest: ids.BlobId, output_path: []const u8) !void { try self.exportFile(digest.sha256, output_path); }

    fn publishManifest(self: *Store, manifest: manifest_mod.Manifest) !void {
        const encoded = try manifest.encode(self.allocator);
        defer self.allocator.free(encoded);
        const path = try self.manifestPath(manifest.digest);
        defer self.allocator.free(path);
        var atomic = try std.Io.Dir.cwd().createFileAtomic(self.io, path, .{ .replace = false });
        defer atomic.deinit(self.io);
        try atomic.file.writePositionalAll(self.io, encoded, 0);
        try atomic.file.sync(self.io);
        crash.hit("content_manifest_synced");
        var published_new=true;
        atomic.link(self.io) catch |err| switch (err) {
            error.PathAlreadyExists => {
                published_new=false;
                const old = try std.Io.Dir.cwd().openFile(self.io, path, .{ .mode = .read_write, .allow_directory = false, .follow_symlinks = false });
                defer old.close(self.io);
                // First published layout wins. Different chunking policies must not
                // change a logical blob ID; verify the existing reconstruction.
                const previous = try self.decodeManifestFile(old, manifest.digest);
                defer self.allocator.free(previous.entries);
                try self.verifyManifest(previous);
                try old.sync(self.io);
            },
            else => return err,
        };
        crash.hit("content_manifest_linked");
        durability.syncParentDirectory(self.allocator, path) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
        crash.hit("content_manifest_directory_synced");
        if(published_new)self.published_manifest_bytes +|= encoded.len;
    }

    pub fn readManifest(self: *Store, digest: [32]u8) !manifest_mod.Manifest {
        const path = try self.manifestPath(digest);
        defer self.allocator.free(path);
        const folder = try self.allocator.print("{s}/manifests", .{self.root});
        defer self.allocator.free(folder);
        var dir = try std.Io.Dir.cwd().openDir(self.io, folder, .{ .follow_symlinks = false });
        defer dir.close(self.io);
        const file = try dir.openFile(self.io, path[(std.mem.lastIndexOfScalar(u8, path, '/') orelse unreachable) + 1..], .{ .allow_directory = false, .follow_symlinks = false });
        defer file.close(self.io);
        return self.decodeManifestFile(file, digest);
    }

    fn decodeManifestFile(self: *Store, file: std.Io.File, digest: [32]u8) !manifest_mod.Manifest {
        const size = (try file.stat(self.io)).size;
        if (size > manifest_mod.max_encoded_bytes) return error.ManifestLimit;
        const encoded = try self.allocator.alloc(u8, @intCast(size));
        defer self.allocator.free(encoded);
        if (try file.readPositionalAll(self.io, encoded, 0) != encoded.len or (try file.stat(self.io)).size != size) return error.InvalidManifest;
        const manifest = try manifest_mod.Manifest.decode(self.allocator, encoded);
        errdefer self.allocator.free(manifest.entries);
        if (!std.mem.eql(u8, &manifest.digest, &digest)) return error.ManifestIdentityMismatch;
        return manifest;
    }

    const Destination = union(enum) { memory: []u8, file: std.Io.File, discard };

    fn reconstruct(self: *Store, manifest: manifest_mod.Manifest, destination: Destination, cached: bool) !void {
        try manifest.validate();
        switch (destination) {
            .memory => |output| if (output.len != manifest.size) return error.InvalidManifest,
            else => {},
        }
        var offset: u64 = 0;
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        for (manifest.entries) |entry| {
            const bytes = if (cached) try self.chunks.getCached(entry.digest) else try self.chunks.get(entry.digest);
            defer self.allocator.free(bytes);
            if (bytes.len != entry.length or offset > manifest.size or bytes.len > manifest.size - offset) return error.InvalidManifest;
            hasher.update(bytes);
            switch (destination) {
                .memory => |output| @memcpy(output[@as(usize, @intCast(offset))..][0..bytes.len], bytes),
                .file => |file| try file.writePositionalAll(self.io, bytes, offset),
                .discard => {},
            }
            offset += bytes.len;
        }
        if (offset != manifest.size) return error.InvalidManifest;
        var actual: [32]u8 = undefined;
        hasher.final(&actual);
        if (!std.mem.eql(u8, &actual, &manifest.digest)) return error.ContentIntegrityFailed;
    }

    pub fn get(self: *Store, digest: [32]u8) ![]u8 {
        return self.getLimited(digest, 1024 * 1024 * 1024);
    }

    pub fn getLimited(self: *Store, digest: [32]u8, limit: u64) ![]u8 {
        const manifest = try self.readManifest(digest);
        defer self.allocator.free(manifest.entries);
        if (manifest.size > limit) return error.ObjectTooLarge;
        const output = try self.allocator.alloc(u8, @intCast(manifest.size));
        errdefer self.allocator.free(output);
        try self.reconstruct(manifest, .{ .memory = output }, true);
        return output;
    }

    pub fn verifyManifest(self: *Store, manifest: manifest_mod.Manifest) !void {
        try self.reconstruct(manifest, .discard, false);
    }

    pub fn verify(self: *Store, digest: [32]u8) !void {
        const manifest = try self.readManifest(digest);
        defer self.allocator.free(manifest.entries);
        try self.reconstruct(manifest, .discard, false);
    }

    /// Partial reads verify every touched chunk and the manifest framing, not
    /// the full logical blob digest. Use verify() for full-blob authentication.
    pub fn readRange(self: *Store, digest: [32]u8, start: u64, len: usize) ![]u8 {
        const manifest = try self.readManifest(digest);
        defer self.allocator.free(manifest.entries);
        if (start > manifest.size or len > manifest.size - start) return error.InvalidRange;
        const out = try self.allocator.alloc(u8, len);
        errdefer self.allocator.free(out);
        if (len == 0) return out;
        const end = start + len;
        var offset: u64 = 0;
        for (manifest.entries) |entry| {
            const next = offset + entry.length;
            if (offset >= end) break;
            if (next > start) {
                const bytes = try self.chunks.getCached(entry.digest);
                defer self.allocator.free(bytes);
                if (bytes.len != entry.length) return error.InvalidManifest;
                const from = @max(start, offset);
                const to = @min(end, next);
                const n: usize = @intCast(to - from);
                @memcpy(out[@as(usize, @intCast(from - start))..][0..n], bytes[@as(usize, @intCast(from - offset))..][0..n]);
            }
            offset = next;
        }
        return out;
    }

    /// Strict range: authenticate the exact complete logical bytes in one
    /// pass, copy only the requested interval, bypass cache for verification.
    pub fn readRangeVerified(self: *Store, digest: [32]u8, start: u64, len: usize) ![]u8 {
        const manifest = try self.readManifest(digest);
        defer self.allocator.free(manifest.entries);
        if (start > manifest.size or len > manifest.size - start) return error.InvalidRange;
        const out = try self.allocator.alloc(u8, len);
        errdefer self.allocator.free(out);
        const end = start + len;
        var offset: u64 = 0;
        var h = std.crypto.hash.sha2.Sha256.init(.{});
        for (manifest.entries) |entry| {
            const bytes = try self.chunks.get(entry.digest);
            defer self.allocator.free(bytes);
            if (bytes.len != entry.length or offset > manifest.size or bytes.len > manifest.size-offset) return error.InvalidManifest;
            const next = offset + bytes.len;
            h.update(bytes);
            if (len != 0 and offset < end and next > start) {
                const from = @max(start, offset);
                const to = @min(end, next);
                const n: usize = @intCast(to-from);
                @memcpy(out[@as(usize, @intCast(from-start))..][0..n], bytes[@as(usize, @intCast(from-offset))..][0..n]);
            }
            offset = next;
        }
        var actual: [32]u8 = undefined; h.final(&actual);
        if (offset != manifest.size or !std.mem.eql(u8, &actual, &digest)) return error.ContentIntegrityFailed;
        return out;
    }

    /// Output is published only after complete reconstruction and digest verification.
    pub fn exportFile(self: *Store, digest: [32]u8, output_path: []const u8) !void {
        const manifest = try self.readManifest(digest);
        defer self.allocator.free(manifest.entries);
        var atomic = try std.Io.Dir.cwd().createFileAtomic(self.io, output_path, .{ .replace = true });
        defer atomic.deinit(self.io);
        try self.reconstruct(manifest, .{ .file = atomic.file }, true);
        try atomic.file.sync(self.io);
        try atomic.replace(self.io);
        durability.syncParentDirectory(self.allocator, output_path) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
    }
};

test "chunked content roundtrip and cross-blob chunk deduplication" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer a.free(root);
    var store = try Store.open(a, std.testing.io, root);
    defer store.deinit();
    const config: chunker.Config = .{ .algorithm = .fixed_v1, .min = 4, .avg = 4, .max = 8 };
    const one = try store.put("abcdefgh", config);
    const two = try store.put("abcdWXYZ", config);
    const before = store.chunks.index.entries.count();
    try std.testing.expect(!std.mem.eql(u8, &one, &two));
    try std.testing.expectEqual(@as(usize, 3), before);
    const restored = try store.get(one);
    defer a.free(restored);
    try std.testing.expectEqualStrings("abcdefgh", restored);
    const range = try store.readRange(one, 3, 3);
    defer a.free(range);
    try std.testing.expectEqualStrings("def", range);
    try std.testing.expectError(error.InvalidRange, store.readRange(one, 7, 2));
    const restored_two = try store.get(two);
    defer a.free(restored_two);
    try std.testing.expectEqualStrings("abcdWXYZ", restored_two);
}


test "streamed writes are split independent and abort never publishes" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer a.free(root);
    var store = try Store.open(a, std.testing.io, root);
    defer store.deinit();
    const config: chunker.Config = .{ .algorithm = .fixed_v1, .min = 2, .avg = 4, .max = 8 };
    const expected = try store.put("abcdefghijk", config);
    var writer = try store.beginWrite(config);
    defer writer.deinit();
    try writer.write("a");
    try writer.write("bcdef");
    try writer.write("ghijk");
    try std.testing.expectEqual(expected, try writer.finish());
    try std.testing.expectError(error.WriterClosed, writer.write("x"));
    try store.verify(expected);
    var abandoned = try store.beginWrite(config);
    defer abandoned.deinit();
    try abandoned.write("cancelled payload");
    abandoned.abort();
    try std.testing.expectError(error.WriterClosed, abandoned.finish());
    var missing: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("cancelled payload", &missing, .{});
    try std.testing.expectError(error.FileNotFound, store.verify(missing));
    const empty = try store.put("", config);
    const bytes = try store.get(empty);
    defer a.free(bytes);
    try std.testing.expectEqual(@as(usize, 0), bytes.len);
}

test "file streaming roundtrip and failed export preserves existing destination" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer a.free(root);
    const input = try std.fmt.allocPrint(a, "{s}/input", .{root});
    defer a.free(input);
    const output = try std.fmt.allocPrint(a, "{s}/output", .{root});
    defer a.free(output);
    const data = try a.alloc(u8, 150 * 1024 + 7);
    defer a.free(data);
    for (data, 0..) |*b, i| b.* = @truncate(i);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = input, .data = data });
    var store = try Store.open(a, std.testing.io, root);
    defer store.deinit();
    const config: chunker.Config = .{ .algorithm = .fixed_v1, .min = 4096, .avg = 8192, .max = 16384 };
    const id = try store.putFile(input, config);
    try store.exportFile(id, output);
    const bytes = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, output, a, .limited(data.len + 1));
    defer a.free(bytes);
    try std.testing.expectEqualSlices(u8, data, bytes);
    var first: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(data[0..8192], &first, .{});
    const locator = store.chunks.index.find(first).?;
    const path = try std.fmt.allocPrint(a, "{s}/packs/pack-{d:0>8}.bin", .{root, locator.pack_id});
    defer a.free(path);
    try std.Io.Dir.cwd().deleteFile(std.testing.io, path);
    try std.testing.expectError(error.FileNotFound, store.exportFile(id, output));
    const preserved = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, output, a, .limited(data.len + 1));
    defer a.free(preserved);
    try std.testing.expectEqualSlices(u8, data, preserved);
}

test "same blob identity survives changed chunk layout" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer a.free(root);
    var store = try Store.open(a, std.testing.io, root);
    defer store.deinit();
    const first = try store.put("abcdefghijkl", .{ .algorithm = .fixed_v1, .min = 2, .avg = 4, .max = 8 });
    const second = try store.put("abcdefghijkl", .{ .algorithm = .fixed_v1, .min = 2, .avg = 8, .max = 8 });
    try std.testing.expectEqual(first, second);
    try store.verify(first);
}


test "finished writer cleanup does not require live store" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try a.print(".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer a.free(root);
    var store = try Store.open(a, std.testing.io, root);
    var writer = store.beginWrite(.{}) catch |err| {
        store.deinit();
        return err;
    };
    writer.write("finished") catch |err| {
        writer.deinit();
        store.deinit();
        return err;
    };
    _ = writer.finish() catch |err| {
        writer.deinit();
        store.deinit();
        return err;
    };
    store.deinit();
    store = undefined;
    writer.deinit();
}

test "shared ingestion publishes distinct blobs in one pack and survives reopen" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{}); defer tmp.cleanup();
    const root = try a.print(".zig-cache/tmp/{s}", .{tmp.sub_path}); defer a.free(root);
    const first = try a.print("{s}/first", .{root}); defer a.free(first);
    const second = try a.print("{s}/second", .{root}); defer a.free(second);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = first, .data = "first payload" });
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = second, .data = "second payload" });
    var ids_out: [3]ids.BlobId = undefined;
    {
        var store = try Store.open(a, std.testing.io, root); defer store.deinit();
        const result = try store.putFilesShared(&.{first, second, first}, .{}, null); defer a.free(result);
        @memcpy(&ids_out, result);
        try std.testing.expectEqual(result[0], result[2]);
        try std.testing.expectEqual(@as(u64, 2), store.chunks.next_id);
    }
    var store = try Store.openReadOnly(a, std.testing.io, root); defer store.deinit();
    for (ids_out, [_][]const u8{"first payload", "second payload", "first payload"}) |id, expected| {
        const data = try store.get(id.sha256); defer a.free(data);
        try std.testing.expectEqualStrings(expected, data);
    }
}
