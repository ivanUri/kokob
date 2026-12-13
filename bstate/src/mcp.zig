const std = @import("std");
const runtime = @import("runtime.zig");
const filesystem = @import("filesystem.zig");
const loader = @import("state_load.zig");
const manifest = @import("manifest.zig");
const diff_mod = @import("diff.zig");

const max_line = 256 * 1024;

const Request = struct {
    jsonrpc: ?[]const u8 = null,
    id: ?std.json.Value = null,
    method: ?[]const u8 = null,
    params: ?std.json.Value = null,
};

const tools_json =
    "{\"tools\":[" ++
    "{\"name\":\"bstate_checkpoint\",\"description\":\"Create an explicit durable BState workspace checkpoint.\",\"annotations\":{\"readOnlyHint\":false,\"destructiveHint\":false,\"idempotentHint\":false},\"inputSchema\":{\"type\":\"object\",\"properties\":{\"workspace\":{\"type\":\"string\"},\"store\":{\"type\":\"string\"},\"name\":{\"type\":\"string\"},\"base\":{\"type\":[\"string\",\"null\"]},\"bin\":{\"type\":\"string\"}},\"required\":[\"workspace\",\"store\",\"name\"],\"additionalProperties\":false}}," ++
    "{\"name\":\"bstate_diff\",\"description\":\"Compare two BState snapshots without changing state.\",\"annotations\":{\"readOnlyHint\":true,\"destructiveHint\":false,\"idempotentHint\":true},\"inputSchema\":{\"type\":\"object\",\"properties\":{\"store\":{\"type\":\"string\"},\"before\":{\"type\":\"string\"},\"after\":{\"type\":\"string\"},\"bin\":{\"type\":\"string\"}},\"required\":[\"store\",\"before\",\"after\"],\"additionalProperties\":false}}," ++
    "{\"name\":\"bstate_status\",\"description\":\"Inspect whether a BState store is initialized and list its snapshots.\",\"annotations\":{\"readOnlyHint\":true,\"destructiveHint\":false,\"idempotentHint\":true},\"inputSchema\":{\"type\":\"object\",\"properties\":{\"store\":{\"type\":\"string\"},\"bin\":{\"type\":\"string\"}},\"required\":[\"store\"],\"additionalProperties\":false}}," ++
    "{\"name\":\"bstate_verify\",\"description\":\"Run KokoB integrity verification for a BState store without changing it.\",\"annotations\":{\"readOnlyHint\":true,\"destructiveHint\":false,\"idempotentHint\":true},\"inputSchema\":{\"type\":\"object\",\"properties\":{\"store\":{\"type\":\"string\"},\"bin\":{\"type\":\"string\"}},\"required\":[\"store\"],\"additionalProperties\":false}}" ++
    "]}";

fn valueField(params: ?std.json.Value, name: []const u8) ?std.json.Value {
    const object = switch (params orelse return null) { .object => |value| value, else => return null };
    return object.get(name);
}

fn requiredString(params: ?std.json.Value, name: []const u8) ![]const u8 {
    return switch (valueField(params, name) orelse return error.MissingArgument) {
        .string => |value| value,
        else => error.InvalidArgument,
    };
}

fn optionalString(params: ?std.json.Value, name: []const u8) !?[]const u8 {
    const value = valueField(params, name) orelse return null;
    return switch (value) {
        .null => null,
        .string => |text| text,
        else => error.InvalidArgument,
    };
}

fn resolve(a: std.mem.Allocator, path: []const u8) ![]const u8 {
    return std.fs.path.resolve(a, &.{path});
}

fn exists(io: std.Io, path: []const u8) bool {
    var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true, .follow_symlinks = false }) catch return false;
    dir.close(io);
    return true;
}

fn nonEmpty(io: std.Io, path: []const u8) !bool {
    var dir = try std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true, .follow_symlinks = false });
    defer dir.close(io);
    var it = dir.iterate();
    return (try it.next(io)) != null;
}

fn jsonAlloc(a: std.mem.Allocator, value: anytype) ![]u8 {
    return std.json.Stringify.valueAlloc(a, value, .{});
}

const SnapshotRow = struct { name: []const u8, count: usize, id: [32]u8 };

fn snapshotRows(a: std.mem.Allocator, rt: *runtime.Runtime) ![]const SnapshotRow {
    var rows: std.ArrayList(SnapshotRow) = .empty;
    errdefer rows.deinit(a);
    var request: @import("kokob").query.Request = .{};
    while (true) {
        var page = try rt.store.listVersionSnapshots(rt.namespace, request);
        defer page.deinit(a);
        for (page.items) |item| {
            try rows.append(a, .{
                .name = try a.dupe(u8, item.name.slice()),
                .count = item.count,
                .id = std.fmt.bytesToHex(item.id.bytes, .lower),
            });
        }
        request.cursor = page.next orelse break;
    }
    return rows.toOwnedSlice(a);
}

fn doStatus(a: std.mem.Allocator, io: std.Io, params: ?std.json.Value) ![]u8 {
    const raw_store = try requiredString(params, "store");
    const store_path = try resolve(a, raw_store);
    defer a.free(store_path);
    const store_exists = exists(io, store_path);
    if (!store_exists) return jsonAlloc(a, .{ .store = store_path, .exists = false, .initialized = false, .snapshots = &.{} });
    if (!try nonEmpty(io, store_path)) return jsonAlloc(a, .{ .store = store_path, .exists = true, .initialized = false, .snapshots = &.{} });
    var rt = runtime.Runtime.openReadOnly(a, io, store_path) catch return jsonAlloc(a, .{ .store = store_path, .exists = true, .initialized = false, .snapshots = &.{} });
    defer rt.close();
    const snapshots = try snapshotRows(a, &rt);
    defer a.free(snapshots);
    return jsonAlloc(a, .{ .store = store_path, .exists = true, .initialized = true, .snapshots = snapshots });
}

fn doCheckpoint(a: std.mem.Allocator, io: std.Io, params: ?std.json.Value) ![]u8 {
    const raw_workspace = try requiredString(params, "workspace");
    const raw_store = try requiredString(params, "store");
    const name = try requiredString(params, "name");
    const base = try optionalString(params, "base");
    const workspace = try resolve(a, raw_workspace);
    defer a.free(workspace);
    const store = try resolve(a, raw_store);
    defer a.free(store);
    const stage = try std.fmt.allocPrint(a, "{s}.mcp-stage", .{store});
    defer a.free(stage);
    try filesystem.validateLayout(store, workspace, stage);
    try std.Io.Dir.cwd().createDir(io, stage, .default_dir);
    defer std.Io.Dir.cwd().deleteDir(io, stage) catch {};
    var rt = try runtime.Runtime.open(a, io, store);
    defer rt.close();
    var parsed: ?std.json.Parsed(manifest.Manifest) = null;
    defer if (parsed) |value| value.deinit();
    if (base) |snapshot| parsed = try loader.load(a, &rt, snapshot);
    const id = try filesystem.captureQuiescentWithBase(a, io, &rt, name, workspace, stage, if (parsed) |value| value.value else null);
    return jsonAlloc(a, .{ .checkpoint = name, .snapshot = std.fmt.bytesToHex(id.bytes, .lower), .consistency = "quiescent-validated", .atomic = false });
}

fn doDiff(a: std.mem.Allocator, io: std.Io, params: ?std.json.Value) ![]u8 {
    const store = try resolve(a, try requiredString(params, "store"));
    defer a.free(store);
    const before_name = try requiredString(params, "before");
    const after_name = try requiredString(params, "after");
    var rt = try runtime.Runtime.openReadOnly(a, io, store);
    defer rt.close();
    const before = try loader.load(a, &rt, before_name);
    defer before.deinit();
    const after = try loader.load(a, &rt, after_name);
    defer after.deinit();
    const rows = try diff_mod.compare(a, before.value, after.value);
    defer a.free(rows);
    var added: std.ArrayList([]const u8) = .empty;
    var deleted: std.ArrayList([]const u8) = .empty;
    var modified: std.ArrayList([]const u8) = .empty;
    defer added.deinit(a);
    defer deleted.deinit(a);
    defer modified.deinit(a);
    for (rows) |row| switch (row.kind) {
        .added => try added.append(a, row.key),
        .removed => try deleted.append(a, row.key),
        .modified => try modified.append(a, row.key),
    };
    const a_rows = try added.toOwnedSlice(a);
    defer a.free(a_rows);
    const d_rows = try deleted.toOwnedSlice(a);
    defer a.free(d_rows);
    const m_rows = try modified.toOwnedSlice(a);
    defer a.free(m_rows);
    return jsonAlloc(a, .{ .added = a_rows, .deleted = d_rows, .modified = m_rows });
}

fn doVerify(a: std.mem.Allocator, io: std.Io, params: ?std.json.Value) ![]u8 {
    const store = try resolve(a, try requiredString(params, "store"));
    defer a.free(store);
    const bin = (try optionalString(params, "bin")) orelse try a.dupe(u8, "kokob");
    defer a.free(bin);
    const argv = [_][]const u8{ bin, "verify", "--json", store };
    const result = try std.process.run(a, io, .{ .argv = &argv, .stdout_limit = .limited(4 * 1024 * 1024), .stderr_limit = .limited(1024 * 1024) });
    defer a.free(result.stdout);
    defer a.free(result.stderr);
    const raw = std.mem.trim(u8, result.stdout, " \t\r\n");
    const report = std.json.parseFromSlice(std.json.Value, a, raw, .{}) catch null;
    defer if (report) |value| value.deinit();
    const code: u8 = switch (result.term) { .exited => |value| value, else => 1 };
    if (report) |value| return jsonAlloc(a, .{ .store = store, .exists = true, .exit_code = code, .report = value.value });
    return jsonAlloc(a, .{ .store = store, .exists = true, .exit_code = code, .report = .{ .status = "operational_error", .stdout = result.stdout, .stderr = result.stderr } });
}

fn callTool(a: std.mem.Allocator, io: std.Io, name: []const u8, params: ?std.json.Value) ![]u8 {
    if (std.mem.eql(u8, name, "bstate_status")) return doStatus(a, io, params);
    if (std.mem.eql(u8, name, "bstate_checkpoint")) return doCheckpoint(a, io, params);
    if (std.mem.eql(u8, name, "bstate_diff")) return doDiff(a, io, params);
    if (std.mem.eql(u8, name, "bstate_verify")) return doVerify(a, io, params);
    return error.UnknownTool;
}

fn writeResponse(a: std.mem.Allocator, io: std.Io, id: ?std.json.Value, result_json: []const u8) !void {
    const id_json = try jsonAlloc(a, id orelse .null);
    defer a.free(id_json);
    const response = try std.fmt.allocPrint(a, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{s}}}\n", .{ id_json, result_json });
    defer a.free(response);
    try std.Io.File.stdout().writeStreamingAll(io, response);
}

fn writeError(a: std.mem.Allocator, io: std.Io, id: ?std.json.Value, code: i32, message: []const u8) !void {
    const response = try jsonAlloc(a, .{ .jsonrpc = "2.0", .id = id orelse .null, .@"error" = .{ .code = code, .message = message } });
    defer a.free(response);
    try std.Io.File.stdout().writeStreamingAll(io, response);
    try std.Io.File.stdout().writeStreamingAll(io, "\n");
}

fn handle(a: std.mem.Allocator, io: std.Io, line: []const u8) !void {
    var parsed = try std.json.parseFromSlice(Request, a, line, .{ .allocate = .alloc_always });
    defer parsed.deinit();
    const request = parsed.value;
    if (!std.mem.eql(u8, request.jsonrpc orelse "", "2.0")) return writeError(a, io, request.id, -32600, "invalid JSON-RPC request");
    const method = request.method orelse return writeError(a, io, request.id, -32600, "invalid JSON-RPC request");
    if (std.mem.eql(u8, method, "notifications/initialized")) return;
    if (std.mem.eql(u8, method, "initialize")) return writeResponse(a, io, request.id, "{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{\"tools\":{\"listChanged\":false}},\"serverInfo\":{\"name\":\"bstate\",\"version\":\"0.3.0-zig\"}}");
    if (std.mem.eql(u8, method, "ping")) return writeResponse(a, io, request.id, "{}");
    if (std.mem.eql(u8, method, "tools/list")) return writeResponse(a, io, request.id, tools_json);
    if (std.mem.eql(u8, method, "resources/list")) return writeResponse(a, io, request.id, "{\"resources\":[]}");
    if (std.mem.eql(u8, method, "prompts/list")) return writeResponse(a, io, request.id, "{\"prompts\":[]}");
    if (!std.mem.eql(u8, method, "tools/call")) return writeError(a, io, request.id, -32601, "method not found");
    const name_value = valueField(request.params, "name") orelse return writeError(a, io, request.id, -32602, "missing tool name");
    const name = switch (name_value) {
        .string => |value| value,
        else => return writeError(a, io, request.id, -32602, "invalid tool name"),
    };
    const args = valueField(request.params, "arguments");
    const result_json = callTool(a, io, name, args) catch |err| {
        if (request.id == null) return;
        const escaped = try jsonAlloc(a, @errorName(err));
        defer a.free(escaped);
        const result = try std.fmt.allocPrint(a, "{{\"content\":[{{\"type\":\"text\",\"text\":{s}}}],\"isError\":true}}", .{escaped});
        defer a.free(result);
        return writeResponse(a, io, request.id, result);
    };
    defer a.free(result_json);
    const content_text = try jsonAlloc(a, std.json.Value{ .string = result_json });
    defer a.free(content_text);
    const result = try std.fmt.allocPrint(a, "{{\"content\":[{{\"type\":\"text\",\"text\":{s}}}],\"structuredContent\":{s}}}", .{ content_text, result_json });
    defer a.free(result);
    return writeResponse(a, io, request.id, result);
}

pub fn main(init: std.process.Init) !void {
    var buffer: [64 * 1024]u8 = undefined;
    var reader = std.Io.File.stdin().readerStreaming(init.io, &buffer);
    while (true) {
        const maybe_line = reader.interface.takeDelimiter('\n') catch |err| return err;
        const line = maybe_line orelse break;
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (trimmed.len == 0) continue;
        if (trimmed.len > max_line) return error.MessageTooLarge;
        handle(init.gpa, init.io, trimmed) catch |err| {
            try writeError(init.gpa, init.io, null, -32603, @errorName(err));
        };
    }
}
