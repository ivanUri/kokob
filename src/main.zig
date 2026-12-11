const std = @import("std");

const Allocator = std.mem.Allocator;
const cwd = std.fs.cwd();
const max_input_bytes = 1024 * 1024 * 1024;

const ManifestEntry = struct {
    key: []const u8,
    digest: []const u8,
};

fn usage() void {
    std.debug.print(
        \\KokoB v0.1 - embedded versioned storage
        \\
        \\Usage:
        \\  kokob init [store]
        \\  kokob put <key> <file> [store]
        \\  kokob snapshot <name> [store]
        \\  kokob list [store]
        \\  kokob get <key> <output-file> [store]
        \\  kokob restore <snapshot> [store]
        \\  kokob verify [store]
        \\
        \\Default store: .kokob
        \\
    , .{});
}

fn storePath(allocator: Allocator, root: []const u8, relative: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, "{s}/{s}", .{ root, relative });
}

fn ensureStore(root: []const u8) !void {
    try cwd.makePath(root);
    const objects = try std.fmt.allocPrint(std.heap.page_allocator, "{s}/objects", .{root});
    defer std.heap.page_allocator.free(objects);
    const state = try std.fmt.allocPrint(std.heap.page_allocator, "{s}/state", .{root});
    defer std.heap.page_allocator.free(state);
    const snapshots = try std.fmt.allocPrint(std.heap.page_allocator, "{s}/snapshots", .{root});
    defer std.heap.page_allocator.free(snapshots);
    try cwd.makePath(objects);
    try cwd.makePath(state);
    try cwd.makePath(snapshots);

    const working = try storePath(std.heap.page_allocator, root, "state/working.manifest");
    defer std.heap.page_allocator.free(working);
    cwd.access(working, .{}) catch {
        try cwd.writeFile(.{ .sub_path = working, .data = "" });
    };
}

fn isSafeName(value: []const u8) bool {
    if (value.len == 0 or value.len > 180) return false;
    for (value) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-' and c != '.') return false;
    }
    return value[0] != '.' or (value.len > 1 and value[1] != '.');
}

fn hashHex(data: []const u8) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(data, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

fn readManifest(allocator: Allocator, path: []const u8) ![]u8 {
    return cwd.readFileAlloc(allocator, path, 64 * 1024 * 1024) catch |err| switch (err) {
        error.FileNotFound => try allocator.dupe(u8, ""),
        else => return err,
    };
}

fn appendEntry(allocator: Allocator, manifest: []const u8, key: []const u8, digest: []const u8) ![]u8 {
    var output = std.array_list.Managed(u8).init(allocator);
    var lines = std.mem.splitScalar(u8, manifest, '\\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const tab = std.mem.indexOfScalar(u8, line, '\\t') orelse continue;
        if (!std.mem.eql(u8, line[0..tab], key)) {
            try output.appendSlice(line);
            try output.append('\\n');
        }
    }
    try output.appendSlice(key);
    try output.append('\\t');
    try output.appendSlice(digest);
    try output.append('\\n');
    return output.toOwnedSlice();
}

fn findDigest(manifest: []const u8, key: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, manifest, '\\n');
    while (lines.next()) |line| {
        const tab = std.mem.indexOfScalar(u8, line, '\\t') orelse continue;
        if (std.mem.eql(u8, line[0..tab], key)) return line[tab + 1 ..];
    }
    return null;
}

fn objectPath(allocator: Allocator, root: []const u8, digest: []const u8) ![]u8 {
    if (digest.len != 64) return error.InvalidDigest;
    const prefix = try std.fmt.allocPrint(allocator, "objects/{s}/{s}", .{ digest[0..2], digest });
    defer allocator.free(prefix);
    return storePath(allocator, root, prefix);
}

fn put(allocator: Allocator, root: []const u8, key: []const u8, input_path: []const u8) !void {
    if (!isSafeName(key)) return error.InvalidKey;
    const data = try cwd.readFileAlloc(allocator, input_path, max_input_bytes);
    defer allocator.free(data);

    const digest_array = hashHex(data);
    const digest = digest_array[0..];
    const object = try objectPath(allocator, root, digest);
    defer allocator.free(object);
    const parent = try std.fmt.allocPrint(allocator, "{s}/objects/{s}", .{ root, digest[0..2] });
    defer allocator.free(parent);
    try cwd.makePath(parent);

    cwd.access(object, .{}) catch {
        try cwd.writeFile(.{ .sub_path = object, .data = data, .flags = .{ .exclusive = true } });
    };

    const manifest_path = try storePath(allocator, root, "state/working.manifest");
    defer allocator.free(manifest_path);
    const manifest = try readManifest(allocator, manifest_path);
    defer allocator.free(manifest);
    const updated = try appendEntry(allocator, manifest, key, digest);
    defer allocator.free(updated);
    try cwd.writeFile(.{ .sub_path = manifest_path, .data = updated });
    std.debug.print("stored {s} ({d} bytes, sha256:{s})\n", .{ key, data.len, digest });
}

fn snapshot(allocator: Allocator, root: []const u8, name: []const u8) !void {
    if (!isSafeName(name)) return error.InvalidSnapshotName;
    const source = try storePath(allocator, root, "state/working.manifest");
    defer allocator.free(source);
    const data = try readManifest(allocator, source);
    defer allocator.free(data);
    const target = try std.fmt.allocPrint(allocator, "{s}/snapshots/{s}.manifest", .{ root, name });
    defer allocator.free(target);
    try cwd.writeFile(.{ .sub_path = target, .data = data, .flags = .{ .exclusive = true } });
    std.debug.print("snapshot created: {s}\n", .{name});
}

fn listSnapshots(allocator: Allocator, root: []const u8) !void {
    const dir_path = try storePath(allocator, root, "snapshots");
    defer allocator.free(dir_path);
    var dir = try cwd.openDir(dir_path, .{ .iterate = true });
    defer dir.close();
    var iterator = dir.iterate();
    while (try iterator.next()) |entry| {
        if (entry.kind == .file and std.mem.endsWith(u8, entry.name, ".manifest")) {
            std.debug.print("{s}\n", .{entry.name[0 .. entry.name.len - ".manifest".len]});
        }
    }
}

fn get(allocator: Allocator, root: []const u8, key: []const u8, output_path: []const u8) !void {
    const manifest_path = try storePath(allocator, root, "state/working.manifest");
    defer allocator.free(manifest_path);
    const manifest = try readManifest(allocator, manifest_path);
    defer allocator.free(manifest);
    const digest = findDigest(manifest, key) orelse return error.KeyNotFound;
    const path = try objectPath(allocator, root, digest);
    defer allocator.free(path);
    const data = try cwd.readFileAlloc(allocator, path, max_input_bytes);
    defer allocator.free(data);
    try cwd.writeFile(.{ .sub_path = output_path, .data = data });
    std.debug.print("restored {s} ({d} bytes)\n", .{ key, data.len });
}

fn restore(allocator: Allocator, root: []const u8, name: []const u8) !void {
    if (!isSafeName(name)) return error.InvalidSnapshotName;
    const source = try std.fmt.allocPrint(allocator, "{s}/snapshots/{s}.manifest", .{ root, name });
    defer allocator.free(source);
    const data = try cwd.readFileAlloc(allocator, source, 64 * 1024 * 1024);
    defer allocator.free(data);
    const target = try storePath(allocator, root, "state/working.manifest");
    defer allocator.free(target);
    try cwd.writeFile(.{ .sub_path = target, .data = data });
    std.debug.print("working state restored from snapshot: {s}\n", .{name});
}

fn verify(allocator: Allocator, root: []const u8) !void {
    const manifest_path = try storePath(allocator, root, "state/working.manifest");
    defer allocator.free(manifest_path);
    const manifest = try readManifest(allocator, manifest_path);
    defer allocator.free(manifest);

    var checked: usize = 0;
    var lines = std.mem.splitScalar(u8, manifest, '\\n');
    while (lines.next()) |line| {
        const tab = std.mem.indexOfScalar(u8, line, '\\t') orelse continue;
        const digest = line[tab + 1 ..];
        const path = try objectPath(allocator, root, digest);
        defer allocator.free(path);
        const data = try cwd.readFileAlloc(allocator, path, max_input_bytes);
        defer allocator.free(data);
        const actual = hashHex(data);
        if (!std.mem.eql(u8, &actual, digest)) return error.IntegrityCheckFailed;
        checked += 1;
    }
    std.debug.print("verified {d} object references\n", .{checked});
}

pub fn main() void {
    run() catch |err| {
        std.debug.print("kokob: {s}\n", .{@errorName(err)});
        usage();
        std.process.exit(1);
    };
}

fn run() !void {
    const allocator = std.heap.page_allocator;
    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);
    if (args.len < 2) {
        usage();
        return;
    }

    const command = args[1];
    const root = if (std.mem.eql(u8, command, "init") or std.mem.eql(u8, command, "list") or std.mem.eql(u8, command, "verify"))
        (if (args.len > 2) args[2] else ".kokob")
    else if (std.mem.eql(u8, command, "put"))
        (if (args.len > 4) args[4] else ".kokob")
    else if (std.mem.eql(u8, command, "snapshot") or std.mem.eql(u8, command, "restore"))
        (if (args.len > 3) args[3] else ".kokob")
    else if (std.mem.eql(u8, command, "get"))
        (if (args.len > 4) args[4] else ".kokob")
    else
        ".kokob";

    if (std.mem.eql(u8, command, "init")) {
        try ensureStore(root);
        std.debug.print("initialized KokoB store at {s}\n", .{root});
    } else if (std.mem.eql(u8, command, "put")) {
        if (args.len < 4) return error.InvalidArguments;
        try ensureStore(root);
        try put(allocator, root, args[2], args[3]);
    } else if (std.mem.eql(u8, command, "snapshot")) {
        if (args.len < 3) return error.InvalidArguments;
        try ensureStore(root);
        try snapshot(allocator, root, args[2]);
    } else if (std.mem.eql(u8, command, "list")) {
        try ensureStore(root);
        try listSnapshots(allocator, root);
    } else if (std.mem.eql(u8, command, "get")) {
        if (args.len < 4) return error.InvalidArguments;
        try get(allocator, root, args[2], args[3]);
    } else if (std.mem.eql(u8, command, "restore")) {
        if (args.len < 3) return error.InvalidArguments;
        try restore(allocator, root, args[2]);
    } else if (std.mem.eql(u8, command, "verify")) {
        try verify(allocator, root);
    } else {
        usage();
        return;
    }
}

test "sha256 hex has 64 characters" {
    const digest = hashHex("kokob");
    try std.testing.expectEqual(@as(usize, 64), digest.len);
}

test "manifest update replaces existing key" {
    const allocator = std.testing.allocator;
    const first = try appendEntry(allocator, "", "page", "abc");
    defer allocator.free(first);
    const second = try appendEntry(allocator, first, "page", "def");
    defer allocator.free(second);
    try std.testing.expectEqualStrings("page\tdef\n", second);
}
