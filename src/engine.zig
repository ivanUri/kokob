const std = @import("std");
const Allocator = std.mem.Allocator;
const build_options = @import("build_options");

const layout = @import("storage/layout.zig");
const Catalog = @import("storage/catalog.zig").Catalog;
const manifest = @import("storage/manifest.zig");
const objects = @import("storage/object_store.zig");
const ContentStore = @import("storage/content_store.zig").Store;
const chunker = @import("storage/chunker.zig");
const ids = @import("core/ids.zig");
pub const version = @import("storage/version_state.zig");
pub const version_event = @import("storage/version_event.zig");
const compression = @import("storage/compression.zig");
const SnapshotRegistry = @import("storage/snapshot_registry.zig").Registry;
const key = @import("core/key.zig");
const backend_mod = @import("storage/backend.zig");
const durability = @import("storage/durability.zig");
const log_mod = @import("storage/log_store.zig");
const checkpoint_image = @import("storage/checkpoint_image.zig");
pub const version_checkpoint = @import("storage/version_checkpoint.zig");
// Production stores retain the 64 MiB segment limit. The Linux crash-hook
// binary uses a small limit to exercise real segment rotation deterministically.
const engine_segment_limit: usize = if (build_options.crash_hooks) 4096 else log_mod.segment_limit;
const Log = log_mod.LogStore(backend_mod.FileSystem, engine_segment_limit);

const state_operation: u8 = 1;
const snapshot_operation: u8 = 2;
const put_operation: u8 = 3;
const max_state_bytes: usize = 60 * 1024 * 1024;

pub const Mutation = union(enum) {
    replace_state: []const u8,
    put_reference: struct { key: []const u8, digest: [64]u8 },
    snapshot: struct { name: []const u8, state: []const u8 },
};

pub const Options = struct {
    /// 1 preserves the legacy behavior; 0 checkpoints only on explicit request.
    /// WAL commit durability is identical in every mode.
    checkpoint_every_transactions: u64 = 1,
    checkpoint_every_operations: u64 = 0,
    read_cache_bytes: usize = 0,
    nonblocking_lock: bool = false,
    reuse_wal_handle: bool = false,
};

pub const RuntimeStats = struct {
    commits: u64 = 0, operations: u64 = 0, payload_bytes: u64 = 0,
    checkpoint_attempts: u64 = 0, checkpoint_successes: u64 = 0, checkpoint_failures: u64 = 0,
    catalog_clones: u64 = 0, registry_clones: u64 = 0, version_clones: u64 = 0,
    content_validations: u64 = 0, validation_reuses: u64 = 0,
    version_stage_event_bytes_borrowed:u64=0, catalog_stage_serialized_bytes:u64=0,
    loose_ingested_bytes:u64=0, packed_ingested_logical_bytes:u64=0,
    loose_new_payload_bytes:u64=0, packed_new_pack_bytes:u64=0, packed_new_manifest_bytes:u64=0,
};

pub const BatchFile = struct { key: []const u8, path: []const u8 };
pub const Engine = struct {
    allocator: Allocator,
    io: std.Io,
    root: []const u8,
    log: Log,
    catalog: Catalog,
    registry: SnapshotRegistry,
    versions: version.State,
    read_only: bool = false,
    content: ?ContentStore = null,
    checkpoint_image_fallback: bool = false,
    options: Options = .{},
    stats: RuntimeStats = .{},
    checkpoint_image_pending: bool = false,

    pub fn open(allocator: Allocator, io: std.Io, root: []const u8) !Engine {
        return openWithOptions(allocator, io, root, .{});
    }

    /// Opens a stable read-only view. Multiple readers may coexist; a writer
    /// cannot acquire the store lock until every reader closes.
    pub fn openReadOnly(allocator: Allocator, io: std.Io, root: []const u8) !Engine {
        return openReadOnlyWithOptions(allocator, io, root, .{});
    }

    pub fn openWithOptions(allocator: Allocator, io: std.Io, root: []const u8, options: Options) !Engine {
        return openMode(allocator, io, root, false, options);
    }
    pub fn openReadOnlyWithOptions(allocator: Allocator, io: std.Io, root: []const u8, options: Options) !Engine {
        return openMode(allocator, io, root, true, options);
    }
    fn openMode(allocator: Allocator, io: std.Io, root: []const u8, read_only: bool, options: Options) !Engine {
        if (options.read_cache_bytes > 64 * 1024 * 1024) return error.CacheBudgetTooLarge;
        if (!read_only) try layout.ensure(allocator, io, root);
        const log = if (read_only)
            try Log.initReadOnly(allocator, .{ .allocator = allocator, .io = io, .lock_nonblocking = options.nonblocking_lock }, root)
        else
            try Log.init(allocator, .{ .allocator = allocator, .io = io, .lock_nonblocking = options.nonblocking_lock, .reuse_write_handle = options.reuse_wal_handle }, root);
        var log_owned = true;
        errdefer if (log_owned) {
            var owned = log;
            owned.deinit();
        };
        var self = Engine{
            .allocator = allocator,
            .io = io,
            .root = try allocator.dupe(u8, root),
            .log = log,
            .catalog = Catalog.init(allocator),
            .registry = SnapshotRegistry.init(allocator),
            .versions = version.State.init(allocator),
            .read_only = read_only,
            .options = options,
        };
        log_owned = false;
        errdefer self.deinit();
        var restored_checkpoint = false;
        var restored_registry = false;
        if (self.log.checkpoint_valid) {
            const image_path = try allocator.print("{s}/state/catalog-{d}.bin", .{ root, self.log.generation % 2 });
            defer allocator.free(image_path);
            const image_bytes = std.Io.Dir.cwd().readFileAlloc(io, image_path, allocator, .limited(checkpoint_image.max_image_bytes)) catch null;
            if (image_bytes) |owned| {
                defer allocator.free(owned);
                if (checkpoint_image.decode(owned)) |image| {
                    if (image.generation == self.log.generation and
                        image.last_sequence == self.log.checkpoint_sequence and
                        image.committed_transactions == self.log.checkpoint_transactions and
                        image.committed_operations == self.log.checkpoint_operations and
                        std.mem.eql(u8, &image.log_digest, &self.log.checkpoint_digest))
                    {
                        if (Catalog.decode(allocator, image.state)) |restored| {
                            self.catalog.deinit();
                            self.catalog = restored;
                            restored_checkpoint = true;
                            if (image.registry) |bytes| {
                                if (SnapshotRegistry.decode(allocator, bytes)) |registry| {
                                    self.registry.deinit();
                                    self.registry = registry;
                                    restored_registry = true;
                                } else |_| {
                                    restored_checkpoint = false;
                                    self.checkpoint_image_fallback = true;
                                }
                            }
                        } else |_| {
                            self.checkpoint_image_fallback = true;
                        }
                    } else {
                        self.checkpoint_image_fallback = true;
                    }
                } else |_| {
                    self.checkpoint_image_fallback = true;
                }
            } else {
                self.checkpoint_image_fallback = true;
            }
        }
        // WAL is authoritative. Until checkpoint acceleration has a verified
        // prefix proof, never apply a suffix to an untrusted derived image.
        // Full replay also handles semantically invalid checkpoint suffixes.
        var replayed = ReplayState{
            .catalog = Catalog.init(allocator),
            .registry = SnapshotRegistry.init(allocator),
            .versions = version.State.init(allocator),
        };
        defer replayed.catalog.deinit();
        defer replayed.registry.deinit();
        defer replayed.versions.deinit();
        _ = try self.log.replay(&replayed, ReplayState.apply);
        if (restored_checkpoint and self.log.checkpoint_sequence == self.log.next_sequence - 1) {
            const expected = try replayed.catalog.encode();
            defer allocator.free(expected);
            const actual = try self.catalog.encode();
            defer allocator.free(actual);
            if (!std.mem.eql(u8, expected, actual)) self.checkpoint_image_fallback = true;
            if (restored_registry) {
                const expected_registry = try replayed.registry.encode();
                defer allocator.free(expected_registry);
                const actual_registry = try self.registry.encode();
                defer allocator.free(actual_registry);
                if (!std.mem.eql(u8, expected_registry, actual_registry)) self.checkpoint_image_fallback = true;
            }
        }
        std.mem.swap(Catalog, &self.catalog, &replayed.catalog);
        std.mem.swap(SnapshotRegistry, &self.registry, &replayed.registry);
        std.mem.swap(version.State, &self.versions, &replayed.versions);

        // One-time migration: the old text manifest is read only when the WAL
        // contains no committed transactions. It is never written by new code.
        if (self.log.committed_transactions == 0) {
            const legacy = try manifest.read(allocator, io, root, "state/working.manifest");
            defer allocator.free(legacy);
            if (legacy.len != 0) {
                if (read_only) {
                    const restored = try Catalog.decode(allocator, legacy);
                    self.catalog.deinit();
                    self.catalog = restored;
                } else {
                    const payload = try allocator.alloc(u8, legacy.len + 1);
                    defer allocator.free(payload);
                    payload[0] = state_operation;
                    @memcpy(payload[1..], legacy);
                    try self.commitOperation(payload);
                }
            }
        }
        return self;
    }

    /// Checked shutdown for callers that may have outstanding streaming handles.
    /// On WriterBusy the engine remains open and retains its lock.
    pub fn close(self: *Engine) !void {
        if (self.content) |*content| {
            if (content.chunks.active_batch) return error.WriterBusy;
        }
        self.deinit();
    }

    /// All active streaming handles must be closed before destruction.
    pub fn deinit(self: *Engine) void {
        if (self.content) |*content| content.deinit();
        self.log.deinit();
        self.registry.deinit();
        self.versions.deinit();
        self.catalog.deinit();
        self.allocator.free(self.root);
    }

    fn transactionIdForOperations(self: *Engine, operations: []const []const u8) [16]u8 {
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        var seq: [8]u8 = undefined;
        std.mem.writeInt(u64, &seq, self.log.next_sequence, .little);
        hasher.update(&seq);
        for (operations) |payload| {
            var len: [8]u8 = undefined;
            std.mem.writeInt(u64, &len, payload.len, .little);
            hasher.update(&len);
            hasher.update(payload);
        }
        var digest: [32]u8 = undefined;
        hasher.final(&digest);
        var id: [16]u8 = undefined;
        @memcpy(&id, digest[0..16]);
        return id;
    }

    fn applyCatalogMutation(current: *Catalog, payload: []const u8) !void {
        if (payload.len == 0) return error.InvalidOperation;
        switch (payload[0]) {
            state_operation => {
                const next = try Catalog.decode(current.allocator, payload[1..]);
                current.deinit();
                current.* = next;
            },
            put_operation => {
                if (payload.len < 3 + 64) return error.InvalidOperation;
                const key_len = std.mem.readInt(u16, payload[1..3], .little);
                if (key_len == 0 or key_len > 180 or payload.len != 3 + key_len + 64) return error.InvalidOperation;
                const logical_key = payload[3 .. 3 + key_len];
                if (!key.isSafeName(logical_key)) return error.InvalidKey;
                try current.put(logical_key, payload[3 + key_len ..]);
            },
            snapshot_operation => {
                if (payload.len < 3) return error.InvalidOperation;
                const name_len = std.mem.readInt(u16, payload[1..3], .little);
                if (name_len == 0 or name_len > 180 or payload.len < 3 + name_len) return error.InvalidOperation;
                if (!key.isSafeName(payload[3 .. 3 + name_len])) return error.InvalidSnapshotName;
                return;
            },
            version.wal_operation, version.wal_import => {},
            else => return error.UnknownOperation,
        }
    }

    pub fn contentStore(self: *Engine, writable: bool) !*ContentStore {
        if (writable and self.read_only) return error.ReadOnly;
        if (writable and self.log.poisoned) return error.WriterPoisoned;
        if (self.content) |*content| {
            if (!writable or !content.chunks.read_only) return content;
            content.deinit();
            self.content = null;
        }
        self.content = if (writable)
            try ContentStore.open(self.allocator, self.io, self.root)
        else
            try ContentStore.openReadOnly(self.allocator, self.io, self.root);
        if (self.read_only) self.content.?.chunks.setCacheBudget(self.options.read_cache_bytes);
        return &self.content.?;
    }

    pub fn verifyBlob(self: *Engine, digest: []const u8, for_commit: bool) !void {
        const verification = if (for_commit)
            objects.verifyForCommit(self.allocator, self.io, self.root, digest)
        else
            objects.verify(self.allocator, self.io, self.root, digest);
        verification catch |err| switch (err) {
            error.FileNotFound => {
                const id = try ids.BlobId.fromHex(digest);
                const content = try self.contentStore(false);
                try content.verifyId(id);
                if (for_commit) try content.syncPublicationDirectories();
            },
            else => return err,
        };
    }

    // Validate externally supplied catalog images before writing any WAL bytes.
    fn validateReferences(self: *Engine, state: []const u8, for_commit: bool) !void {
        if (state.len > max_state_bytes) return error.StateTooLarge;
        var parsed = try Catalog.decode(self.allocator, state);
        defer parsed.deinit();
        var it = parsed.entries.valueIterator();
        while (it.next()) |digest| try self.verifyBlob(digest, for_commit);
    }

    /// Publish a materialized version projection as an ordinary WAL import.
    /// The import is authoritative only because it is itself a committed WAL
    /// operation; the older WAL records remain in the log for audit and hash
    /// chain integrity. Replay applies the same reset deterministically.
    fn compactVersions(self: *Engine) anyerror!void {
        if (!self.versions.needsCompaction()) return;
        const projection = try self.versions.encodeProjection();
        defer self.allocator.free(projection);
        if (projection.len + 1 > Log.max_batch_payload_bytes) return error.VersionProjectionLimit;
        const payload = try self.allocator.alloc(u8, projection.len + 1);
        defer self.allocator.free(payload);
        payload[0] = version.wal_import;
        @memcpy(payload[1..], projection);
        try self.commitOperations(&.{payload});
    }

    fn commitOperations(self: *Engine, operations: []const []const u8) !void {
        if (self.read_only) return error.ReadOnly;
        if (self.log.poisoned) return error.WriterPoisoned;
        if (operations.len == 0 or operations.len > Log.max_batch_operations) return error.InvalidBatchOperationCount;
        var total_bytes: usize = 0;
        for (operations) |payload| {
            if (payload.len > @import("core/format.zig").max_record_payload - 16) return error.PayloadTooLarge;
            total_bytes = std.math.add(usize, total_bytes, payload.len) catch return error.TransactionTooLarge;
            if (total_bytes > Log.max_batch_payload_bytes) return error.TransactionTooLarge;
        }

        var staged_registry: ?SnapshotRegistry = null;
        defer if (staged_registry) |*registry| registry.deinit();
        var staged_state: ?Catalog = null;
        defer if (staged_state) |*state| state.deinit();
        var validated = std.AutoHashMap([64]u8, void).init(self.allocator);
        defer validated.deinit();
        var staged_versions: ?version.State = null;
        var compact_versions = false;
        defer if (staged_versions) |*state| state.deinit();
        for (operations) |payload| {
            if (payload.len == 0) return error.InvalidOperation;
            if (payload[0] == version.wal_operation or payload[0] == version.wal_import) {
                if (staged_versions == null) {
                    staged_versions = try self.versions.stage();
                    self.stats.version_clones +|= 1;
                    self.stats.version_stage_event_bytes_borrowed +|= self.versions.journal_bytes;
                }
                if (staged_versions) |*state| try state.applyWal(payload);
            }
            if (payload[0] == state_operation) try self.validateReferences(payload[1..], true);
            if (payload[0] == snapshot_operation) {
                if (payload.len < 3) return error.InvalidOperation;
                const name_len = std.mem.readInt(u16, payload[1..3], .little);
                if (payload.len < 3 + @as(usize, name_len)) return error.InvalidOperation;
                try self.validateReferences(payload[3 + @as(usize, name_len)..], true);
            }
            switch (payload[0]) {
                state_operation, put_operation => {
                    if (staged_state == null) {
                        staged_state = if (payload[0] == state_operation) Catalog.init(self.allocator) else try self.catalog.clone();
                        if (payload[0] == put_operation) {
                            self.stats.catalog_clones +|= 1;
                            self.stats.catalog_stage_serialized_bytes +|= self.catalog.serialized_size;
                        }
                    }
                    if (staged_state) |*state| try applyCatalogMutation(state, payload);
                    if (payload[0] == put_operation) try self.validateOnce(&validated, payload[payload.len-64..][0..64].*);
                },
                snapshot_operation => {
                    // Validate operation framing without cloning the catalog.
                    try applyCatalogMutation(&self.catalog, payload);
                    if (staged_registry == null) {
                        staged_registry = try self.registry.clone();
                        self.stats.registry_clones +|= 1;
                    }
                    if (staged_registry) |*registry| try registry.apply(payload);
                },
                version.wal_operation, version.wal_import => {},
                else => return error.UnknownOperation,
            }
        }

        if (staged_versions) |*state| {
            // Check only newly introduced immutable revision references before
            // committing. Import into an empty version state checks all.
            for (state.revision_order.items[self.versions.revision_order.items.len..]) |revision_id| {
                const rev = state.revisions.get(revision_id.bytes).?;
                if (rev.blob) |blob| {
                    const hex = std.fmt.bytesToHex(blob.sha256, .lower);
                    try self.validateOnce(&validated, hex);
                }
            }
        }
        if (staged_versions) |*state| {
            var pins = state.pins.keyIterator();
            while (pins.next()) |digest| {
                if (self.versions.pins.contains(digest.*)) continue;
                const hex = std.fmt.bytesToHex(digest.*, .lower);
                try self.validateOnce(&validated, hex);
            }
        }
        const id = self.transactionIdForOperations(operations);
        try self.log.beginReservedBatch(id, operations.len, total_bytes);
        errdefer self.log.abort();
        @import("storage/crash_hook.zig").hit("wal-begin");
        for (operations) |payload| try self.log.operation(payload);
        @import("storage/crash_hook.zig").hit("wal-operations");
        self.log.commit() catch {
            self.log.poisoned = true;
            return error.CommitOutcomeUnknown;
        };

        @import("storage/crash_hook.zig").hit("wal-committed");
        if (staged_state) |state| {
            self.catalog.deinit();
            self.catalog = state;
            staged_state = null;
        }
        if (staged_registry) |registry| {
            self.registry.deinit();
            self.registry = registry;
            staged_registry = null;
        }
        if (staged_versions) |*state| {
            compact_versions = state.needsCompaction();
            state.adopt(&self.versions);
            staged_versions = null;
        }

        @import("storage/crash_hook.zig").hit("catalog-published");
        self.stats.commits +|= 1;
        self.stats.operations +|= operations.len;
        self.stats.payload_bytes +|= total_bytes;
        if (self.checkpointDue()) self.checkpointNow() catch |err| {
            std.debug.print("kokob: checkpoint/image deferred: {s}\n", .{@errorName(err)});
        };
        if (compact_versions) self.compactVersions() catch |err| {
            std.debug.print("kokob: version projection deferred: {s}\n", .{@errorName(err)});
        };
    }

    fn validateOnce(self: *Engine, validated: *std.AutoHashMap([64]u8, void), digest: [64]u8) !void {
        if (validated.contains(digest)) { self.stats.validation_reuses +|= 1; return; }
        try self.verifyBlob(&digest, true);
        try validated.put(digest, {});
        self.stats.content_validations +|= 1;
    }

    pub fn checkpointDue(self: *const Engine) bool {
        if (self.checkpoint_image_pending) return true;
        const tx = self.options.checkpoint_every_transactions;
        const ops = self.options.checkpoint_every_operations;
        return (tx != 0 and (self.log.committed_transactions -| self.log.checkpoint_transactions) >= tx) or
            (ops != 0 and (self.log.committed_operations -| self.log.checkpoint_operations) >= ops);
    }

    /// Failure affects derived checkpoint availability only, never an already
    /// committed transaction. No implicit checkpoint on deinit.
    pub fn checkpointNow(self: *Engine) !void {
        try self.requireVersionWriter();
        if (self.log.active_transaction) return error.TransactionAlreadyActive;
        self.stats.checkpoint_attempts +|= 1;
        self.checkpoint_image_pending = true;
        errdefer self.stats.checkpoint_failures +|= 1;
        try self.writeDerivedCheckpoint();
        self.checkpoint_image_pending = false;
        self.checkpoint_image_fallback = false;
        self.stats.checkpoint_successes +|= 1;
    }

    fn writeDerivedCheckpoint(self: *Engine) !void {
        if (self.log.generation == std.math.maxInt(u64)) return error.CheckpointGenerationLimit;
        try self.log.checkpoint();
        @import("storage/crash_hook.zig").hit("checkpoint-published");
        const serialized = try self.catalog.encode();
        defer self.allocator.free(serialized);
        const registry_bytes = try self.registry.encode();
        defer self.allocator.free(registry_bytes);
        const image = try checkpoint_image.encode(self.allocator, .{
            .generation = self.log.generation,
            .last_sequence = self.log.checkpoint_sequence,
            .committed_transactions = self.log.checkpoint_transactions,
            .committed_operations = self.log.checkpoint_operations,
            .log_digest = self.log.checkpoint_digest,
            .state = serialized,
            .registry = registry_bytes,
        });
        defer self.allocator.free(image);
        const image_path = try self.allocator.print("{s}/state/catalog-{d}.bin", .{ self.root, self.log.generation % 2 });
        defer self.allocator.free(image_path);
        try self.log.backend.atomicWrite(image_path, image);
        @import("storage/crash_hook.zig").hit("image-published");
    }

    fn selectedVersionAnchor(self: *const Engine) ?version_checkpoint.Anchor {
        if (!self.log.checkpoint_valid) return null;
        return .{
            .generation = self.log.generation, .sequence = self.log.checkpoint_sequence,
            .transactions = self.log.checkpoint_transactions, .operations = self.log.checkpoint_operations,
            .digest = self.log.checkpoint_digest,
        };
    }

    /// Explicit opt-in: publish a derived journal at a fresh legacy anchor.
    /// Normal open and normal checkpoint never consume or write this file.
    pub fn createVersionCheckpoint(self: *Engine) !version_checkpoint.Report {
        try self.requireMaintenanceWriter();
        try self.log.verifyIntegrity();
        if (self.log.needs_recovery) return error.RecoveryRequired;
        try self.verifyReplayEquivalence();
        try self.checkpointNow();
        const anchor = self.selectedVersionAnchor() orelse return error.CheckpointUnavailable;
        const bytes = try version_checkpoint.encode(self.allocator, anchor, &self.versions);
        defer self.allocator.free(bytes);
        const folder = try self.allocator.print("{s}/state", .{self.root});
        defer self.allocator.free(folder);
        var dir = try std.Io.Dir.cwd().openDir(self.io, folder, .{ .follow_symlinks = false });
        defer dir.close(self.io);
        const existing: ?std.Io.File = dir.openFile(self.io, version_checkpoint.filename, .{ .allow_directory = false, .follow_symlinks = false }) catch |err| switch (err) {
            error.FileNotFound => null,
            else => return err,
        };
        if (existing) |file| file.close(self.io);
        const path = try self.allocator.print("{s}/{s}", .{folder, version_checkpoint.filename});
        defer self.allocator.free(path);
        var atomic = try std.Io.Dir.cwd().createFileAtomic(self.io, path, .{ .replace = true });
        defer atomic.deinit(self.io);
        try atomic.file.writePositionalAll(self.io, bytes, 0);
        @import("storage/crash_hook.zig").hit("version_checkpoint_written");
        try atomic.file.sync(self.io);
        @import("storage/crash_hook.zig").hit("version_checkpoint_synced");
        try atomic.replace(self.io);
        @import("storage/crash_hook.zig").hit("version_checkpoint_replaced");
        try durability.syncDirectory(self.allocator, folder);
        @import("storage/crash_hook.zig").hit("version_checkpoint_directory_synced");
        return self.inspectVersionCheckpoint();
    }

    /// Read-only shadow comparison. A valid but divergent journal is never
    /// allowed to affect live recovery or retention. Operational errors propagate.
    pub fn inspectVersionCheckpoint(self: *Engine) !version_checkpoint.Report {
        if (self.log.poisoned or self.log.active_transaction) return error.WriterBusy;
        const anchor = self.selectedVersionAnchor() orelse return .{ .status = .no_anchor };
        var report: version_checkpoint.Report = .{ .status = .missing, .anchor = anchor };
        const folder = try self.allocator.print("{s}/state", .{self.root});
        defer self.allocator.free(folder);
        var dir = try std.Io.Dir.cwd().openDir(self.io, folder, .{ .follow_symlinks = false });
        defer dir.close(self.io);
        const file = dir.openFile(self.io, version_checkpoint.filename, .{ .allow_directory = false, .follow_symlinks = false }) catch |err| switch (err) {
            error.FileNotFound => return report,
            error.SymLinkLoop, error.IsDir => { report.status = .invalid; return report; },
            else => return err,
        };
        defer file.close(self.io);
        const size = (try file.stat(self.io)).size;
        if (size > version_checkpoint.max_image_bytes) { report.status = .invalid; return report; }
        const bytes = try self.allocator.alloc(u8, @intCast(size));
        defer self.allocator.free(bytes);
        report.image_bytes = bytes.len;
        if (try file.readPositionalAll(self.io, bytes, 0) != bytes.len or (try file.stat(self.io)).size != size) {
            report.status = .invalid; return report;
        }
        const image = version_checkpoint.decode(bytes) catch {
            report.status = .invalid; return report;
        };
        report.candidate_anchor = image.anchor;
        report.prefix_events = image.events;
        if (!anchor.eql(image.anchor)) { report.status = .stale; return report; }
        var candidate = version.State.decode(self.allocator, image.journal) catch |err| {
            if (err == error.OutOfMemory) return err;
            report.status = .invalid; return report;
        };
        defer candidate.deinit();
        var prefix = version.State.init(self.allocator);
        defer prefix.deinit();
        const comparison = try self.log.replayCheckpointShadow(&prefix, &candidate, recoverVersionOnly, version.State.equivalent);
        report.suffix_operations = comparison.suffix_operations;
        report.final_events = prefix.events.items.len;
        if (!prefix.equivalent(&self.versions)) return error.VersionReplayMismatch;
        report.status = if (!comparison.prefix_matches) .prefix_mismatch else if (!candidate.equivalent(&prefix)) .suffix_mismatch else .matched;
        return report;
    }

    /// Regenerate both derived slots from independently verified WAL state.
    /// Never repair authoritative bytes or silently discard corruption.
    pub fn rebuildDerivedCheckpoints(self: *Engine) !void {
        try self.requireMaintenanceWriter();
        try self.log.verifyIntegrity();
        if (self.log.needs_recovery) return error.RecoveryRequired;
        try self.verifyReplayEquivalence();
        if (self.log.generation > std.math.maxInt(u64)-2) return error.CheckpointGenerationLimit;
        const folder = try self.allocator.print("{s}/state", .{self.root});
        defer self.allocator.free(folder);
        var dir = try std.Io.Dir.cwd().openDir(self.io, folder, .{ .follow_symlinks = false });
        defer dir.close(self.io);
        for ([_][]const u8{ "checkpoint-0.bin", "checkpoint-1.bin", "catalog-0.bin", "catalog-1.bin" }) |name| {
            const file = dir.openFile(self.io, name, .{ .allow_directory = false, .follow_symlinks = false }) catch |err| switch (err) {
                error.FileNotFound => continue,
                else => return err,
            };
            file.close(self.io);
        }
        try self.writeDerivedCheckpoint();
        try self.writeDerivedCheckpoint();
        try self.log.validateCheckpoint();
        if (!self.log.checkpoint_valid or self.log.invalid_checkpoint_slots != 0) return error.CheckpointRepairFailed;
        self.checkpoint_image_fallback = false;
    }

    pub fn transact(self: *Engine, mutations: []const Mutation) !void {
        if (self.read_only) return error.ReadOnly;
        if (self.log.poisoned) return error.WriterPoisoned;
        if (mutations.len == 0 or mutations.len > Log.max_batch_operations) return error.InvalidBatchOperationCount;
        // Enforce the aggregate encoded budget before allocating payload copies
        // or reading referenced blobs. A large slice may reuse the same input.
        var total_bytes: usize = 0;
        for (mutations) |mutation| {
            const payload_len: usize = switch (mutation) {
                .replace_state => |data| blk: {
                    if (data.len > max_state_bytes) return error.StateTooLarge;
                    break :blk data.len + 1;
                },
                .put_reference => |put| blk: {
                    if (!key.isSafeName(put.key) or put.key.len > 180) return error.InvalidKey;
                    break :blk 3 + put.key.len + 64;
                },
                .snapshot => |snap| blk: {
                    if (!key.isSafeName(snap.name) or snap.name.len > 180) return error.InvalidSnapshotName;
                    if (snap.state.len > max_state_bytes) return error.StateTooLarge;
                    break :blk 3 + snap.name.len + snap.state.len;
                },
            };
            if (payload_len > @import("core/format.zig").max_record_payload - 16) return error.PayloadTooLarge;
            total_bytes = std.math.add(usize, total_bytes, payload_len) catch return error.TransactionTooLarge;
            if (total_bytes > Log.max_batch_payload_bytes) return error.TransactionTooLarge;
        }
        const encoded = try self.allocator.alloc([]u8, mutations.len);
        var initialized: usize = 0;
        defer {
            for (encoded[0..initialized]) |payload| self.allocator.free(payload);
            self.allocator.free(encoded);
        }
        const views = try self.allocator.alloc([]const u8, mutations.len);
        defer self.allocator.free(views);
        for (mutations, 0..) |mutation, i| {
            encoded[i] = switch (mutation) {
                .replace_state => |data| blk: {
                    if (data.len > max_state_bytes) return error.StateTooLarge;
                    const payload = try self.allocator.alloc(u8, data.len + 1);
                    payload[0] = state_operation;
                    @memcpy(payload[1..], data);
                    break :blk payload;
                },
                .put_reference => |put| blk: {
                    if (!key.isSafeName(put.key) or put.key.len > 180) return error.InvalidKey;
                    const payload = try self.allocator.alloc(u8, 3 + put.key.len + 64);
                    payload[0] = put_operation;
                    std.mem.writeInt(u16, payload[1..3], @intCast(put.key.len), .little);
                    @memcpy(payload[3 .. 3 + put.key.len], put.key);
                    @memcpy(payload[3 + put.key.len ..], &put.digest);
                    break :blk payload;
                },
                .snapshot => |snap| blk: {
                    if (!key.isSafeName(snap.name) or snap.name.len > 180) return error.InvalidSnapshotName;
                    if (snap.state.len > max_state_bytes) return error.StateTooLarge;
                    const payload = try self.allocator.alloc(u8, 3 + snap.name.len + snap.state.len);
                    payload[0] = snapshot_operation;
                    std.mem.writeInt(u16, payload[1..3], @intCast(snap.name.len), .little);
                    @memcpy(payload[3 .. 3 + snap.name.len], snap.name);
                    @memcpy(payload[3 + snap.name.len ..], snap.state);
                    break :blk payload;
                },
            };
            initialized += 1;
            views[i] = encoded[i];
        }
        try self.commitOperations(views);
    }

    fn commitOperation(self: *Engine, payload: []const u8) !void {
        const operations = [_][]const u8{payload};
        return self.commitOperations(&operations);
    }

    fn recoverVersionOnly(state: *version.State, _: [16]u8, payload: []const u8) !void {
        state.applyWal(payload) catch |err| {
            if (err == error.OutOfMemory) return err;
            return error.InvalidVersionJournal;
        };
    }

    fn recoverSnapshotOnly(self: *Engine, _: [16]u8, payload: []const u8) !void {
        if (payload.len == 0) return error.InvalidOperation;
        if (payload[0] == snapshot_operation) try self.registry.apply(payload);
    }

    fn recoverCatalogOnly(self: *Engine, _: [16]u8, payload: []const u8) !void {
        try applyCatalogMutation(&self.catalog, payload);
    }

    fn applyRecoveredOperation(self: *Engine, id: [16]u8, payload: []const u8) !void {
        try self.recoverSnapshotOnly(id, payload);
        try self.recoverCatalogOnly(id, payload);
    }

    fn applyRecoveredFull(self: *Engine, id: [16]u8, payload: []const u8) !void {
        try self.applyRecoveredOperation(id, payload);
        try recoverVersionOnly(&self.versions, id, payload);
    }

    pub fn putFile(self: *Engine, logical_key: []const u8, input_path: []const u8) !void {
        if (self.read_only) return error.ReadOnly;
        if (!key.isSafeName(logical_key)) return error.InvalidKey;
        if (self.log.poisoned) return error.WriterPoisoned;
        const result = try objects.putFile(self.allocator, self.io, self.root, input_path);
        self.stats.loose_ingested_bytes +|= result.size;
        if(result.published_new)self.stats.loose_new_payload_bytes +|= result.size;
        try self.transact(&.{.{ .put_reference = .{ .key = logical_key, .digest = result.digest } }});
        std.debug.print("stored {s} ({d} bytes, sha256:{s})\n", .{ logical_key, result.size, &result.digest });
    }

    /// Opt-in packed representation. WAL and catalog keep the same logical
    /// SHA-256 identity; chunks and manifest are published before the WAL.
    pub fn putChunkedFile(self: *Engine, logical_key: []const u8, input_path: []const u8, config: chunker.Config, policy: ?compression.Policy) !void {
        if (self.read_only) return error.ReadOnly;
        if (!key.isSafeName(logical_key) or logical_key.len > 180) return error.InvalidKey;
        if (self.log.poisoned) return error.WriterPoisoned;
        const store = try self.contentStore(true);
        const before=store.ingested_logical_bytes;
        const before_pack=store.chunks.published_pack_bytes;
        const before_manifest=store.published_manifest_bytes;
        const digest = try store.putFileId(input_path, config, policy);
        self.stats.packed_ingested_logical_bytes +|= store.ingested_logical_bytes -| before;
        self.stats.packed_new_pack_bytes +|= store.chunks.published_pack_bytes -| before_pack;
        self.stats.packed_new_manifest_bytes +|= store.published_manifest_bytes -| before_manifest;
        const hex = std.fmt.bytesToHex(digest.sha256, .lower);
        try self.transact(&.{.{ .put_reference = .{ .key = logical_key, .digest = hex } }});
    }

    /// One durable WAL transaction for multiple files. Content publication
    /// precedes commit; a failed batch may leave only unreferenced blobs.
    pub fn putFiles(self: *Engine, files: []const BatchFile, is_packed: bool) !void {
        try self.requireVersionWriter();
        if (files.len == 0 or files.len > Log.max_batch_operations) return error.InvalidBatchOperationCount;
        var budget: usize = 0;
        var names = std.StringHashMap(void).init(self.allocator);
        defer names.deinit();
        for (files) |entry| {
            if (!key.isSafeName(entry.key)) return error.InvalidKey;
            if (names.contains(entry.key)) return error.DuplicateCatalogKey;
            try names.put(entry.key, {});
            budget += 67 + entry.key.len;
            if (budget > Log.max_batch_payload_bytes) return error.TransactionTooLarge;
        }
        const mutations = try self.allocator.alloc(Mutation, files.len);
        defer self.allocator.free(mutations);
        for (files, 0..) |entry, i| {
            const digest = if (is_packed) blk: {
                const store = try self.contentStore(true);
                const before=store.ingested_logical_bytes;
        const before_pack=store.chunks.published_pack_bytes;
        const before_manifest=store.published_manifest_bytes;
                const id = try store.putFileId(entry.path, .{}, null);
                self.stats.packed_ingested_logical_bytes +|= store.ingested_logical_bytes -| before;
        self.stats.packed_new_pack_bytes +|= store.chunks.published_pack_bytes -| before_pack;
        self.stats.packed_new_manifest_bytes +|= store.published_manifest_bytes -| before_manifest;
                break :blk std.fmt.bytesToHex(id.sha256, .lower);
            } else blk: {
                const result=try objects.putFile(self.allocator,self.io,self.root,entry.path);
                self.stats.loose_ingested_bytes +|= result.size;
        if(result.published_new)self.stats.loose_new_payload_bytes +|= result.size;
                break :blk result.digest;
            };
            mutations[i] = .{ .put_reference = .{ .key = entry.key, .digest = digest } };
        }
        try self.transact(mutations);
    }

    pub fn getFile(self: *Engine, logical_key: []const u8, output_path: []const u8) !void {
        if (self.log.poisoned) return error.WriterPoisoned;
        const digest = self.catalog.find(logical_key) orelse return error.KeyNotFound;
        try self.exportBlob(digest, output_path);
    }

    pub const RangeIntegrity = enum { full_blob, touched_chunks };
    /// Returned bytes belong to the Engine allocator. Loose objects always
    /// authenticate the entire blob. Packed range mode is explicitly weaker.
    pub fn readBlobRange(self: *Engine, blob: ids.BlobId, start: u64, len: usize, integrity: RangeIntegrity) ![]u8 {
        if (self.log.poisoned) return error.WriterPoisoned;
        const hex = std.fmt.bytesToHex(blob.sha256, .lower);
        return objects.readRangeVerified(self.allocator, self.io, self.root, &hex, start, len) catch |err| switch (err) {
            error.FileNotFound => blk: {
                const store = try self.contentStore(false);
                break :blk if (integrity == .full_blob)
                    try store.readRangeVerified(blob.sha256, start, len)
                else try store.readRange(blob.sha256, start, len);
            },
            else => return err,
        };
    }

    /// Reads and authenticates a complete logical blob. The loose and packed
    /// backends are deliberately hidden behind the SDK boundary so callers do
    /// not need to know which storage representation owns the content.
    pub fn readBlob(self: *Engine, blob: ids.BlobId) ![]u8 {
        return self.readBlobLimited(blob, 1024 * 1024 * 1024);
    }

    pub fn readBlobLimited(self: *Engine, blob: ids.BlobId, limit: u64) ![]u8 {
        if (self.log.poisoned) return error.WriterPoisoned;
        const hex = std.fmt.bytesToHex(blob.sha256, .lower);
        return objects.getLimited(self.allocator, self.io, self.root, &hex, limit) catch |err| switch (err) {
            error.FileNotFound => blk: {
                const store = try self.contentStore(false);
                break :blk try store.getLimited(blob.sha256, limit);
            },
            else => return err,
        };
    }

    pub fn readKeyRange(self: *Engine, logical_key: []const u8, start: u64, len: usize, integrity: RangeIntegrity) ![]u8 {
        const digest = self.catalog.find(logical_key) orelse return error.KeyNotFound;
        return self.readBlobRange(try ids.BlobId.fromHex(&digest), start, len, integrity);
    }

    pub const WalIoStats = struct { handle_opens: u64, handle_reuses: u64, counters:backend_mod.IoCounters };
    pub fn walIoStats(self: *const Engine) WalIoStats {
        return .{ .handle_opens = self.log.backend.write_handle_opens, .handle_reuses = self.log.backend.write_handle_reuses, .counters = self.log.backend.counters };
    }

    pub fn cacheStats(self: *const Engine) @import("storage/read_cache.zig").Stats {
        if (self.content) |*store| return store.chunks.cache.stats;
        return .{};
    }

    pub fn exportBlob(self: *Engine, digest: [64]u8, output_path: []const u8) !void {
        if (self.log.poisoned) return error.WriterPoisoned;
        objects.exportFile(self.allocator, self.io, self.root, &digest, output_path) catch |err| switch (err) {
            error.FileNotFound => {
                // Only fall back when the loose source is absent, not when an
                // output path or other operation failed.
                objects.verify(self.allocator, self.io, self.root, &digest) catch |source_err| switch (source_err) {
                    error.FileNotFound => {
                        const id = try ids.BlobId.fromHex(&digest);
                        const store = try self.contentStore(false);
                        return store.exportId(id, output_path);
                    },
                    else => return source_err,
                };
                return err;
            },
            else => return err,
        };
    }

    pub fn requireVersionWriter(self: *Engine) !void {
        if (self.read_only) return error.ReadOnly;
        if (self.log.poisoned) return error.WriterPoisoned;
    }

    /// Events are caller-owned canonical buffers created by version_event.
    /// All are validated against a staged state and committed in one WAL batch.
    pub fn transactVersions(self: *Engine, events: []const []const u8) !void {
        try self.requireVersionWriter();
        if (events.len == 0 or events.len > Log.max_batch_operations) return error.InvalidBatchOperationCount;
        var total: usize = 0;
        for (events) |event| {
            if (event.len == 0 or event.len >= @import("core/format.zig").max_record_payload - 16) return error.InvalidVersionEvent;
            total = std.math.add(usize, total, event.len + 1) catch return error.TransactionTooLarge;
            if (total > Log.max_batch_payload_bytes) return error.TransactionTooLarge;
        }
        const views = try self.allocator.alloc([]const u8, events.len);
        defer self.allocator.free(views);
        const bytes = try self.allocator.alloc(u8, total);
        defer self.allocator.free(bytes);
        var offset: usize = 0;
        for (events, 0..) |event, i| {
            bytes[offset] = version.wal_operation;
            @memcpy(bytes[offset+1..][0..event.len], event);
            views[i] = bytes[offset..][0..event.len+1];
            offset += event.len+1;
        }
        try self.commitOperations(views);
    }

    fn commitVersion(self: *Engine, event: []const u8) !void { try self.transactVersions(&.{event}); }

    pub fn createNamespace(self: *Engine, name: []const u8) !ids.NamespaceId {
        try self.requireVersionWriter();
        const event = try version_event.namespaceEvent(self.allocator, name);
        defer self.allocator.free(event);
        try self.commitVersion(event);
        return version_event.namespaceId(name);
    }

    pub fn appendRevision(self: *Engine, ns: ids.NamespaceId, name: []const u8, blob: ?ids.BlobId, metadata: []const u8) !ids.RevisionId {
        try self.requireVersionWriter();
        const event = try version_event.revisionEvent(self.allocator, ns, name, self.versions.last(ns, name), blob, metadata);
        defer self.allocator.free(event);
        try self.commitVersion(event);
        return self.versions.last(ns, name).?;
    }

    pub fn putRevisionFile(self: *Engine, ns: ids.NamespaceId, name: []const u8, input_path: []const u8, metadata: []const u8, is_packed: bool) !ids.RevisionId {
        try self.requireVersionWriter();
        try version_event.validName(name);
        try version_event.validMetadata(metadata);
        if (!self.versions.namespaces.contains(ns.bytes)) return error.NamespaceNotFound;
        const blob = try @import("storage/revision_ingest.zig").ingestRevision(self, input_path, is_packed);
        return self.appendRevision(ns, name, blob, metadata);
    }

    /// Ingests an immutable in-memory payload and appends its version event.
    /// This is used for bounded control objects (for example BState's
    /// versioned manifest); ordinary workspace files should use file-backed
    /// ingestion to keep memory bounded.
    pub fn putRevisionBytes(self: *Engine, ns: ids.NamespaceId, name: []const u8, bytes: []const u8, metadata: []const u8) !ids.RevisionId {
        try self.requireVersionWriter();
        try version_event.validName(name);
        try version_event.validMetadata(metadata);
        if (!self.versions.namespaces.contains(ns.bytes)) return error.NamespaceNotFound;
        const digest = try objects.put(self.allocator, self.io, self.root, bytes);
        const blob = try ids.BlobId.fromHex(&digest);
        return self.appendRevision(ns, name, blob, metadata);
    }

    pub fn deleteVersionObject(self: *Engine, ns: ids.NamespaceId, name: []const u8, metadata: []const u8) !ids.RevisionId {
        return self.appendRevision(ns, name, null, metadata);
    }

    pub fn exportRevision(self: *Engine, id: ids.RevisionId, output_path: []const u8) !void {
        const rev = self.versions.revisions.get(id.bytes) orelse return error.RevisionNotFound;
        const blob = rev.blob orelse return error.ObjectDeleted;
        try self.exportBlob(std.fmt.bytesToHex(blob.sha256, .lower), output_path);
    }

    pub fn exportVersionHead(self: *Engine, ns: ids.NamespaceId, name: []const u8, output_path: []const u8) !void {
        const rev = self.versions.head(ns, name) orelse return error.ObjectNotFound;
        try self.exportRevision(rev.id, output_path);
    }

    pub fn restoreRevision(self: *Engine, ns: ids.NamespaceId, name: []const u8, id: ids.RevisionId) !ids.RevisionId {
        try self.requireVersionWriter();
        const rev = self.versions.revisions.get(id.bytes) orelse return error.RevisionNotFound;
        const obj = version_event.objectId(ns, name);
        if (!std.mem.eql(u8, &obj.bytes, &rev.object.bytes)) return error.RevisionConflict;
        // Copy metadata before staging can replace the old state.
        return self.appendRevision(ns, name, rev.blob, rev.metadata);
    }

    pub fn createVersionSnapshot(self: *Engine, ns: ids.NamespaceId, name: []const u8, selected: ?[]const version_event.Item, metadata: []const u8) !ids.SnapshotId {
        try self.requireVersionWriter();
        const items = if (selected) |list| try self.allocator.dupe(version_event.Item, list) else try self.versions.capture(self.allocator, ns);
        defer self.allocator.free(items);
        const event = try version_event.snapshotEvent(self.allocator, ns, name, selected == null, items, metadata);
        defer self.allocator.free(event);
        try self.commitVersion(event);
        return version_event.snapshotId(ns, name);
    }

    pub fn restoreVersionSnapshot(self: *Engine, id: ids.SnapshotId) !void {
        try self.requireVersionWriter();
        const event = try version_event.restoreEvent(self.allocator, id);
        defer self.allocator.free(event);
        try self.commitVersion(event);
    }

    pub fn setVersionTag(self: *Engine, ns: ids.NamespaceId, name: []const u8, target: ?version_event.Target) !void {
        try self.requireVersionWriter();
        const event = try version_event.tagEvent(self.allocator, ns, name, target);
        defer self.allocator.free(event);
        try self.commitVersion(event);
    }

    /// A bundle directory must be empty and exclusively controlled by the
    /// caller. The journal is published last as its completion marker.
    pub fn exportVersionBundle(self: *Engine, destination: []const u8) !void {
        if (self.log.poisoned) return error.WriterPoisoned;
        const cwd = std.Io.Dir.cwd();
        try cwd.createDirPath(self.io, destination);
        var dir = try cwd.openDir(self.io, destination, .{ .iterate = true, .follow_symlinks = false });
        defer dir.close(self.io);
        var it = dir.iterate();
        if ((try it.next(self.io)) != null) return error.BundleNotEmpty;
        const journal = try self.versions.encode();
        defer self.allocator.free(journal);
        var seen = std.AutoHashMap([32]u8, void).init(self.allocator);
        defer seen.deinit();
        var revisions = self.versions.revisions.valueIterator();
        while (revisions.next()) |rev| if (rev.blob) |blob| {
            const entry = try seen.getOrPut(blob.sha256);
            if (entry.found_existing) continue;
            const hex = std.fmt.bytesToHex(blob.sha256, .lower);
            const path = try self.allocator.print("{s}/{s}.blob", .{ destination, &hex });
            defer self.allocator.free(path);
            try self.exportBlob(hex, path);
        };
        var pins = self.versions.pins.keyIterator();
        while (pins.next()) |digest| {
            const entry = try seen.getOrPut(digest.*);
            if (entry.found_existing) continue;
            const hex = std.fmt.bytesToHex(digest.*, .lower);
            const path = try self.allocator.print("{s}/{s}.blob", .{ destination, &hex });
            defer self.allocator.free(path);
            try self.exportBlob(hex, path);
        }
        const path = try self.allocator.print("{s}/versions.kovj", .{destination});
        defer self.allocator.free(path);
        var atomic = try cwd.createFileAtomic(self.io, path, .{ .replace = false });
        defer atomic.deinit(self.io);
        try atomic.file.writePositionalAll(self.io, journal, 0);
        try atomic.file.sync(self.io);
        try atomic.link(self.io);
        durability.syncParentDirectory(self.allocator, path) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
        durability.syncParentDirectory(self.allocator, destination) catch |err| switch (err) { error.DirectorySyncUnsupported => {}, else => return err };
    }

    /// Import all historical logical bytes, check the journal and content
    /// identities, then publish the entire version graph with a single WAL
    /// operation. Failed import may leave orphan blobs, never a partial graph.
    pub fn importVersionBundle(self: *Engine, source: []const u8) !void {
        try self.requireVersionWriter();
        if (self.versions.events.items.len != 0 or self.versions.next_ordinal != 0) return error.VersionStateNotEmpty;
        var dir = try std.Io.Dir.cwd().openDir(self.io, source, .{ .follow_symlinks = false });
        defer dir.close(self.io);
        const file = try dir.openFile(self.io, "versions.kovj", .{ .allow_directory = false, .follow_symlinks = false });
        defer file.close(self.io);
        const size = (try file.stat(self.io)).size;
        if (size > version.max_projection_bytes or size >= Log.max_batch_payload_bytes) return error.TransactionTooLarge;
        const journal = try self.allocator.alloc(u8, @intCast(size));
        defer self.allocator.free(journal);
        if (try file.readPositionalAll(self.io, journal, 0) != journal.len or (try file.stat(self.io)).size != size) return error.InvalidVersionJournal;
        var imported = try version.State.decode(self.allocator, journal);
        defer imported.deinit();
        var seen = std.AutoHashMap([32]u8, void).init(self.allocator);
        defer seen.deinit();
        var revisions = imported.revisions.valueIterator();
        while (revisions.next()) |rev| if (rev.blob) |blob| {
            const entry = try seen.getOrPut(blob.sha256);
            if (entry.found_existing) continue;
            const hex = std.fmt.bytesToHex(blob.sha256, .lower);
            const filename = try self.allocator.print("{s}.blob", .{&hex});
            defer self.allocator.free(filename);
            // The caller controls the source directory for the duration of
            // import. Hash verification remains mandatory after ingestion.
            const check = try dir.openFile(self.io, filename, .{ .allow_directory = false, .follow_symlinks = false });
            defer check.close(self.io);
            const result = try objects.putHandle(self.allocator, self.io, self.root, check);
            if (!std.mem.eql(u8, &result.digest, &hex)) return error.BundleContentMismatch;
        };
        var pins = imported.pins.keyIterator();
        while (pins.next()) |digest| {
            const entry = try seen.getOrPut(digest.*);
            if (entry.found_existing) continue;
            const hex = std.fmt.bytesToHex(digest.*, .lower);
            const filename = try self.allocator.print("{s}.blob", .{&hex});
            defer self.allocator.free(filename);
            const check = try dir.openFile(self.io, filename, .{ .allow_directory = false, .follow_symlinks = false });
            defer check.close(self.io);
            const result = try objects.putHandle(self.allocator, self.io, self.root, check);
            if (!std.mem.eql(u8, &result.digest, &hex)) return error.BundleContentMismatch;
        }
        try self.importVersionJournal(journal);
    }

    pub fn setBlobPin(self: *Engine, blob: ids.BlobId, retain: bool) !void {
        try self.requireVersionWriter();
        const event = try version_event.pinEvent(self.allocator, blob, retain);
        defer self.allocator.free(event);
        try self.commitVersion(event);
    }

    pub fn importVersionJournal(self: *Engine, journal: []const u8) !void {
        try self.requireVersionWriter();
        if (self.versions.events.items.len != 0 or self.versions.next_ordinal != 0) return error.VersionStateNotEmpty;
        if (journal.len > version.max_projection_bytes or journal.len >= Log.max_batch_payload_bytes) return error.TransactionTooLarge;
        const payload = try self.allocator.alloc(u8, journal.len + 1);
        defer self.allocator.free(payload);
        payload[0] = version.wal_import;
        @memcpy(payload[1..], journal);
        try self.commitOperation(payload);
    }

    pub fn snapshot(self: *Engine, name: []const u8) !void {
        if (self.read_only) return error.ReadOnly;
        if (!key.isSafeName(name) or name.len > 180) return error.InvalidSnapshotName;
        const serialized = try self.catalog.encode();
        defer self.allocator.free(serialized);
        try self.transact(&.{.{ .snapshot = .{ .name = name, .state = serialized } }});
    }

    pub fn restore(self: *Engine, name: []const u8) !void {
        if (self.read_only) return error.ReadOnly;
        if (self.log.poisoned) return error.WriterPoisoned;
        const data = self.registry.entries.get(name) orelse return error.SnapshotNotFound;
        try self.transact(&.{.{ .replace_state = data }});
    }

    pub fn listSnapshots(self: *Engine) !void {
        if (self.log.poisoned) return error.WriterPoisoned;
        var it = self.registry.entries.keyIterator();
        while (it.next()) |name| std.debug.print("{s}\n", .{name.*});
    }

    const ReplayState = struct {
        catalog: Catalog,
        registry: SnapshotRegistry,
        versions: version.State,

        fn apply(self: *@This(), _: [16]u8, payload: []const u8) !void {
            if (payload.len == 0) return error.InvalidOperation;
            try applyCatalogMutation(&self.catalog, payload);
            if (payload[0] == snapshot_operation) try self.registry.apply(payload);
            try recoverVersionOnly(&self.versions, @splat(0), payload);
        }
    };

    fn verifyReplayEquivalence(self: *Engine) !void {
        if (self.log.committed_transactions == 0) {
            var empty_versions = version.State.init(self.allocator);
            defer empty_versions.deinit();
            if (!empty_versions.equivalent(&self.versions)) return error.VersionReplayMismatch;
            return;
        }
        var state = ReplayState{
            .catalog = Catalog.init(self.allocator),
            .registry = SnapshotRegistry.init(self.allocator),
            .versions = version.State.init(self.allocator),
        };
        defer state.catalog.deinit();
        defer state.registry.deinit();
        defer state.versions.deinit();
        _ = try self.log.replay(&state, ReplayState.apply);
        const expected = try state.catalog.encode();
        defer self.allocator.free(expected);
        const actual = try self.catalog.encode();
        defer self.allocator.free(actual);
        if (!std.mem.eql(u8, expected, actual)) return error.CatalogReplayMismatch;
        const expected_registry = try state.registry.encode();
        defer self.allocator.free(expected_registry);
        const actual_registry = try self.registry.encode();
        defer self.allocator.free(actual_registry);
        if (!std.mem.eql(u8, expected_registry, actual_registry)) return error.SnapshotReplayMismatch;
        if (!state.versions.equivalent(&self.versions)) return error.VersionReplayMismatch;
    }

    pub fn verify(self: *Engine) !usize {
        if (self.log.poisoned) return error.WriterPoisoned;
        try self.log.verifyIntegrity();
        try self.verifyReplayEquivalence();
        var checked: usize = 0;
        var it = self.catalog.entries.valueIterator();
        while (it.next()) |digest| {
            try self.verifyBlob(digest, false);
            checked += 1;
        }
        var snapshots_it = self.registry.entries.valueIterator();
        while (snapshots_it.next()) |state| try self.validateReferences(state.*, false);
        var revisions = self.versions.revisions.valueIterator();
        while (revisions.next()) |rev| if (rev.blob) |blob| {
            const hex = std.fmt.bytesToHex(blob.sha256, .lower);
            try self.verifyBlob(&hex, false);
        };
        var pins = self.versions.pins.keyIterator();
        while (pins.next()) |digest| {
            const hex = std.fmt.bytesToHex(digest.*, .lower);
            try self.verifyBlob(&hex, false);
        }
        return checked;
    }

    pub const IntegrityDiagnosticKind = enum { missing_object, corrupt_object, stale_temporary, invalid_checkpoint_slot, unexpected_entry };

    pub const IntegrityDiagnostic = struct {
        kind: IntegrityDiagnosticKind = .unexpected_entry,
        path: [256]u8 = @splat(0),
        path_len: u16 = 0,
    };

    pub const max_integrity_diagnostics: usize = 128;
    pub const IntegrityReport = struct {
        current_references: usize = 0,
        version_namespaces: usize = 0,
        version_objects: usize = 0,
        version_revisions: usize = 0,
        version_snapshots: usize = 0,
        version_tags: usize = 0,
        pinned_blobs: usize = 0,
        unique_reachable: usize = 0,
        physical_objects: usize = 0,
        packed_objects: usize = 0,
        pack_count: u64 = 0,
        unique_chunks: usize = 0,
        chunk_references: u64 = 0,
        packed_logical_bytes: u64 = 0,
        unique_chunk_bytes: u64 = 0,
        stored_chunk_bytes: u64 = 0,
        pack_bytes: u64 = 0,
        manifest_bytes: u64 = 0,
        physical_chunk_records: u64 = 0,
        physical_stored_bytes: u64 = 0,
        referenced_unique_chunks: usize = 0,
        referenced_unique_bytes: u64 = 0,
        referenced_stored_bytes: u64 = 0,
        orphan_objects: usize = 0,
        stale_temporary: usize = 0,
        invalid_checkpoint_slots: u64 = 0,
        missing_objects: usize = 0,
        corrupt_objects: usize = 0,
        recovery_required: bool = false,
        incomplete_transactions: u64 = 0,
        unexpected_entries: usize = 0,
        checkpoint_image_fallback: bool = false,
        directory_sync_supported: bool = true,
        diagnostic_count: usize = 0,
        diagnostics_truncated: bool = false,
        diagnostics: [max_integrity_diagnostics]IntegrityDiagnostic = undefined,
    };

    fn addIntegrityDiagnostic(report: *IntegrityReport, kind: IntegrityDiagnosticKind, path: []const u8) void {
        if (report.diagnostic_count >= report.diagnostics.len) {
            report.diagnostics_truncated = true;
            return;
        }
        const diagnostic = &report.diagnostics[report.diagnostic_count];
        diagnostic.kind = kind;
        const length = @min(path.len, diagnostic.path.len);
        @memcpy(diagnostic.path[0..length], path[0..length]);
        diagnostic.path_len = @intCast(length);
        report.diagnostic_count += 1;
    }

    pub fn isAtomicTemporaryName(name: []const u8) bool {
        if (std.mem.endsWith(u8, name, ".atomic-tmp") or std.mem.indexOf(u8, name, ".atomic-tmp-") != null) return true;
        // Zig File.Atomic fallback uses a same-directory temporary basename
        // made from a random u64 rendered as 16 lowercase hexadecimal digits.
        return name.len == 16 and isHex(name);
    }

    fn isKnownStateEntry(name: []const u8) bool {
        return std.mem.eql(u8, name, "writer.lock") or
            std.mem.eql(u8, name, "working.manifest") or
            std.mem.eql(u8, name, "checkpoint-0.bin") or
            std.mem.eql(u8, name, "checkpoint-1.bin") or
            std.mem.eql(u8, name, "catalog-0.bin") or
            std.mem.eql(u8, name, "catalog-1.bin") or
            std.mem.eql(u8, name, version_checkpoint.filename);
    }

    fn scanStateDirectory(self: *Engine, report: *IntegrityReport) !void {
        const path = try self.allocator.print("{s}/state", .{self.root});
        defer self.allocator.free(path);
        var dir = try std.Io.Dir.cwd().openDir(self.io, path, .{ .iterate = true, .follow_symlinks = false });
        defer dir.close(self.io);
        var it = dir.iterate();
        while (try it.next(self.io)) |entry| {
            const diagnostic_path = try self.allocator.print("state/{s}", .{entry.name});
            defer self.allocator.free(diagnostic_path);
            if (entry.kind == .file and isAtomicTemporaryName(entry.name)) {
                report.stale_temporary += 1;
                addIntegrityDiagnostic(report, .stale_temporary, diagnostic_path);
            } else if (entry.kind != .file or !isKnownStateEntry(entry.name)) {
                report.unexpected_entries += 1;
                addIntegrityDiagnostic(report, .unexpected_entry, diagnostic_path);
            }
        }
    }

    fn scanSegmentsDirectory(self: *Engine, report: *IntegrityReport) !void {
        const path = try self.allocator.print("{s}/segments", .{self.root});
        defer self.allocator.free(path);
        var dir = try std.Io.Dir.cwd().openDir(self.io, path, .{ .iterate = true, .follow_symlinks = false });
        defer dir.close(self.io);
        var it = dir.iterate();
        while (try it.next(self.io)) |entry| {
            if (entry.kind == .file and std.mem.startsWith(u8, entry.name, "segment-") and std.mem.endsWith(u8, entry.name, ".log")) continue;
            const diagnostic_path = try self.allocator.print("segments/{s}", .{entry.name});
            defer self.allocator.free(diagnostic_path);
            report.unexpected_entries += 1;
            addIntegrityDiagnostic(report, .unexpected_entry, diagnostic_path);
        }
    }

    fn markCatalog(self: *Engine, reachable: *std.StringHashMap(bool), catalog: *const Catalog) !void {
        var it = catalog.entries.valueIterator();
        while (it.next()) |digest| {
            if (reachable.contains(digest)) continue;
            if (reachable.count() >= 1024 * 1024) return error.IntegrityResourceLimit;
            const owned = try self.allocator.dupe(u8, digest);
            errdefer self.allocator.free(owned);
            try reachable.put(owned, false);
        }
    }

    /// Canonical lowercase hex check used by physical inventory.
    pub fn isHex(value: []const u8) bool {
        for (value) |c| if (!(c >= '0' and c <= '9') and !(c >= 'a' and c <= 'f')) return false;
        return true;
    }

    fn scanPackedContent(self: *Engine, report: *IntegrityReport, reachable: *std.StringHashMap(bool)) !void {
        const manifests = try self.allocator.print("{s}/manifests", .{self.root});
        defer self.allocator.free(manifests);
        const packs = try self.allocator.print("{s}/packs", .{self.root});
        defer self.allocator.free(packs);
        var pack_dir = std.Io.Dir.cwd().openDir(self.io, packs, .{ .iterate = true, .follow_symlinks = false }) catch |err| switch (err) {
            error.FileNotFound => {
                // Legacy stores have neither directory.
                var dir = std.Io.Dir.cwd().openDir(self.io, manifests, .{ .follow_symlinks = false }) catch |manifest_err| switch (manifest_err) {
                    error.FileNotFound => return,
                    else => return manifest_err,
                };
                dir.close(self.io);
                return error.MissingPack;
            },
            else => return err,
        };
        defer pack_dir.close(self.io);
        var pack_it = pack_dir.iterate();
        while (try pack_it.next(self.io)) |entry| {
            if (entry.kind == .file and std.mem.startsWith(u8, entry.name, "pack-") and std.mem.endsWith(u8, entry.name, ".bin")) continue;
            const path = try self.allocator.print("packs/{s}", .{entry.name});
            defer self.allocator.free(path);
            if (entry.kind == .file and isAtomicTemporaryName(entry.name)) {
                report.stale_temporary += 1;
                addIntegrityDiagnostic(report, .stale_temporary, path);
            } else {
                report.unexpected_entries += 1;
                addIntegrityDiagnostic(report, .unexpected_entry, path);
            }
        }
        // Rebuild from disk even when the Engine has a cached index.
        var store = try ContentStore.openReadOnly(self.allocator, self.io, self.root);
        defer store.deinit();
        report.pack_count = store.chunks.next_id - 1;
        report.pack_bytes = store.chunks.physical_bytes;
        report.unique_chunks = store.chunks.index.entries.count();
        report.physical_chunk_records = store.chunks.index.physical_records;
        report.physical_stored_bytes = store.chunks.index.physical_stored_bytes;
        var referenced = std.AutoHashMap([32]u8, void).init(self.allocator);
        defer referenced.deinit();
        var locators = store.chunks.index.entries.valueIterator();
        while (locators.next()) |loc| {
            report.unique_chunk_bytes += loc.length;
            report.stored_chunk_bytes += loc.stored_length;
        }
        var dir = std.Io.Dir.cwd().openDir(self.io, manifests, .{ .iterate = true, .follow_symlinks = false }) catch |err| switch (err) {
            error.FileNotFound => return, // interrupted first publication, orphan packs
            else => return err,
        };
        defer dir.close(self.io);
        var it = dir.iterate();
        while (try it.next(self.io)) |entry| {
            const path = try self.allocator.print("manifests/{s}", .{entry.name});
            defer self.allocator.free(path);
            if (entry.kind == .file and isAtomicTemporaryName(entry.name)) {
                report.stale_temporary += 1;
                addIntegrityDiagnostic(report, .stale_temporary, path);
                continue;
            }
            if (entry.kind != .file or entry.name.len != 69 or !std.mem.endsWith(u8, entry.name, ".kobm") or !isHex(entry.name[0..64])) {
                report.unexpected_entries += 1;
                addIntegrityDiagnostic(report, .unexpected_entry, path);
                continue;
            }
            const hex = entry.name[0..64];
            if (reachable.getPtr(hex)) |found| {
                found.* = true;
            } else {
                report.orphan_objects += 1;
            }
            report.physical_objects += 1;
            report.packed_objects += 1;
            const id = try ids.BlobId.fromHex(hex);
            const manifest_data = store.readManifest(id.sha256) catch |err| {
                if (!isContentCorruption(err)) return err;
                report.corrupt_objects += 1;
                addIntegrityDiagnostic(report, .corrupt_object, path);
                continue;
            };
            defer self.allocator.free(manifest_data.entries);
            report.packed_logical_bytes += manifest_data.size;
            report.chunk_references += manifest_data.entries.len;
            report.manifest_bytes += manifest_data.encodedSize();
            for (manifest_data.entries) |chunk| {
                const loc = store.chunks.index.find(chunk.digest) orelse continue;
                const slot = try referenced.getOrPut(chunk.digest);
                if (!slot.found_existing) {
                    report.referenced_unique_chunks += 1;
                    report.referenced_unique_bytes += loc.length;
                    report.referenced_stored_bytes += loc.stored_length;
                }
            }
            store.verifyManifest(manifest_data) catch |err| {
                if (!isContentCorruption(err)) return err;
                report.corrupt_objects += 1;
                addIntegrityDiagnostic(report, .corrupt_object, path);
            };
        }
    }

    pub fn isContentCorruption(err: anyerror) bool {
        return err == error.MissingPack or err == error.InvalidPackInventory or err == error.InvalidPackSeal or
            err == error.InvalidPackHeader or err == error.TornPackRecord or err == error.CorruptChunk or
            err == error.InvalidChunkLength or err == error.InvalidChunkConfig or err == error.InvalidChunkLocator or err == error.InvalidCompressedFrame or
            err == error.MissingChunk or err == error.InvalidManifest or err == error.ManifestLimit or
            err == error.ManifestIdentityMismatch or err == error.ContentIntegrityFailed or err == error.FileNotFound or
            err == error.SymLinkLoop or err == error.IsDir;
    }

    /// Owned canonical digests, including legacy heads/snapshots, all P2
    /// revisions and explicit pins. Single root definition shared with GC.
    /// Call only under the owning Engine lock. Maintenance cannot overlap a
    /// WAL transaction or a live streaming batch, and must invalidate cached locators.
    pub fn requireMaintenanceWriter(self: *Engine) !void {
        try self.requireVersionWriter();
        if (self.log.active_transaction) return error.TransactionAlreadyActive;
        if (self.content) |*content| {
            if (content.chunks.active_batch) return error.WriterBusy;
            if (content.chunks.poisoned) return error.WriterPoisoned;
        }
        if (!durability.directorySyncSupported()) return error.DirectorySyncUnsupported;
    }

    pub fn clearContentCache(self: *Engine) void {
        // Never invalidate the backing store of an outstanding writer.
        if (self.content) |*content| {
            if (content.chunks.active_batch) return;
            content.deinit();
        }
        self.content = null;
    }

    pub fn collectRetentionRoots(self: *Engine) !std.StringHashMap(bool) {
        var reachable = std.StringHashMap(bool).init(self.allocator);
        errdefer {
            var keys = reachable.keyIterator();
            while (keys.next()) |k| self.allocator.free(k.*);
            reachable.deinit();
        }
        try self.markCatalog(&reachable, &self.catalog);
        var states = self.registry.entries.valueIterator();
        while (states.next()) |state| {
            var catalog = try Catalog.decode(self.allocator, state.*);
            defer catalog.deinit();
            try self.markCatalog(&reachable, &catalog);
        }
        // Every immutable P2 revision remains a retention root, including
        // superseded and deleted object histories. Legacy roots remain unchanged.
        var revisions = self.versions.revisions.valueIterator();
        while (revisions.next()) |rev| if (rev.blob) |blob| {
            const hex = std.fmt.bytesToHex(blob.sha256, .lower);
            if (reachable.contains(&hex)) continue;
            if (reachable.count() >= 1024 * 1024) return error.IntegrityResourceLimit;
            const owned = try self.allocator.dupe(u8, &hex);
            errdefer self.allocator.free(owned);
            try reachable.put(owned, false);
        };
        var pins = self.versions.pins.keyIterator();
        while (pins.next()) |digest| {
            const hex = std.fmt.bytesToHex(digest.*, .lower);
            if (reachable.contains(&hex)) continue;
            if (reachable.count() >= 1024 * 1024) return error.IntegrityResourceLimit;
            const owned = try self.allocator.dupe(u8, &hex);
            errdefer self.allocator.free(owned);
            try reachable.put(owned, false);
        }
        return reachable;
    }

    pub fn freeRetentionRoots(self: *Engine, roots: *std.StringHashMap(bool)) void {
        var keys = roots.keyIterator();
        while (keys.next()) |k| self.allocator.free(k.*);
        roots.deinit();
    }

    pub fn verifyInventory(self: *Engine) !IntegrityReport {
        if (self.log.poisoned) return error.WriterPoisoned;
        // WAL and independent replay remain authoritative. Missing/corrupt
        // objects are diagnostics and must not abort the rest of the inventory.
        try self.log.verifyIntegrity();
        try self.verifyReplayEquivalence();

        var report: IntegrityReport = .{
            .current_references = self.catalog.entries.count(),
            .version_namespaces = self.versions.namespaces.count(),
            .version_objects = self.versions.objects.count(),
            .version_revisions = self.versions.revisions.count(),
            .version_snapshots = self.versions.snapshots.count(),
            .version_tags = self.versions.tags.count(),
            .pinned_blobs = self.versions.pins.count(),
            .invalid_checkpoint_slots = self.log.invalid_checkpoint_slots,
            .recovery_required = self.log.needs_recovery,
            .incomplete_transactions = self.log.incomplete_transactions,
            .checkpoint_image_fallback = self.checkpoint_image_fallback,
            .directory_sync_supported = durability.directorySyncSupported(),
        };
        if ((self.log.invalid_checkpoint_slot_mask & 1) != 0) addIntegrityDiagnostic(&report, .invalid_checkpoint_slot, "state/checkpoint-0.bin");
        if ((self.log.invalid_checkpoint_slot_mask & 2) != 0) addIntegrityDiagnostic(&report, .invalid_checkpoint_slot, "state/checkpoint-1.bin");

        var reachable = try self.collectRetentionRoots();
        defer self.freeRetentionRoots(&reachable);
        report.unique_reachable = reachable.count();

        try self.scanStateDirectory(&report);
        try self.scanSegmentsDirectory(&report);

        // Mark found roots in place; memory scales with reachable references.
        // Physical counts include both loose and packed representations.

        const path = try self.allocator.print("{s}/objects", .{self.root});
        defer self.allocator.free(path);
        var dir = try std.Io.Dir.cwd().openDir(self.io, path, .{ .iterate = true, .follow_symlinks = false });
        defer dir.close(self.io);
        var shards = dir.iterate();
        while (try shards.next(self.io)) |shard| {
            if (shard.kind != .directory or shard.name.len != 2 or !isHex(shard.name)) {
                const diagnostic_path = try self.allocator.print("objects/{s}", .{shard.name});
                defer self.allocator.free(diagnostic_path);
                report.unexpected_entries += 1;
                addIntegrityDiagnostic(&report, .unexpected_entry, diagnostic_path);
                continue;
            }
            var sub = try dir.openDir(self.io, shard.name, .{ .iterate = true, .follow_symlinks = false });
            defer sub.close(self.io);
            var files = sub.iterate();
            while (try files.next(self.io)) |entry| {
                const diagnostic_path = try self.allocator.print("objects/{s}/{s}", .{ shard.name, entry.name });
                defer self.allocator.free(diagnostic_path);
                if (entry.kind == .file and isAtomicTemporaryName(entry.name)) {
                    report.stale_temporary += 1;
                    addIntegrityDiagnostic(&report, .stale_temporary, diagnostic_path);
                    continue;
                }
                if (entry.kind != .file or entry.name.len != 64 or !isHex(entry.name) or !std.mem.eql(u8, entry.name[0..2], shard.name)) {
                    report.unexpected_entries += 1;
                    addIntegrityDiagnostic(&report, .unexpected_entry, diagnostic_path);
                    continue;
                }
                // Open relative to the already-open shard and refuse symlink
                // traversal. This closes the enumerate-then-open TOCTOU window.
                const file = sub.openFile(self.io, entry.name, .{ .allow_directory = false, .follow_symlinks = false }) catch |err| switch (err) {
                    error.SymLinkLoop, error.IsDir => {
                        report.unexpected_entries += 1;
                        addIntegrityDiagnostic(&report, .unexpected_entry, diagnostic_path);
                        continue;
                    },
                    else => return err,
                };
                if (reachable.getPtr(entry.name)) |found| {
                    found.* = true;
                } else {
                    report.orphan_objects += 1;
                }
                report.physical_objects += 1;
                const verification = blk: {
                    defer file.close(self.io);
                    break :blk objects.verifyFile(self.io, file, entry.name);
                };
                verification catch |err| switch (err) {
                    error.IntegrityCheckFailed, error.ObjectTooLarge => {
                        report.corrupt_objects += 1;
                        addIntegrityDiagnostic(&report, .corrupt_object, diagnostic_path);
                    },
                    else => return err,
                };
            }
        }

        try self.scanPackedContent(&report, &reachable);
        var missing = reachable.iterator();
        while (missing.next()) |entry| {
            if (entry.value_ptr.*) continue;
            report.missing_objects += 1;
            addIntegrityDiagnostic(&report, .missing_object, entry.key_ptr.*);
        }
        return report;
    }

    pub fn checkpointValid(self: *const Engine) bool {
        return self.log.checkpoint_valid;
    }

    pub fn directorySyncSupported() bool {
        return @import("storage/durability.zig").directorySyncSupported();
    }
};


test "engine put is visible only after commit and survives close reopen" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/store", .{tmp.sub_path});
    defer a.free(root);
    const input_path = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/input.bin", .{tmp.sub_path});
    defer a.free(input_path);
    const output_path = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/output.bin", .{tmp.sub_path});
    defer a.free(output_path);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = input_path, .data = "durable engine payload" });

    {
        var engine = try Engine.open(a, std.testing.io, root);
        try engine.putFile("sample", input_path);
        try std.testing.expectEqual(@as(usize, 1), try engine.verify());
        engine.deinit();
    }
    {
        var reopened = try Engine.open(a, std.testing.io, root);
        try std.testing.expectEqual(@as(usize, 1), try reopened.verify());
        try reopened.getFile("sample", output_path);
        const output = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, output_path, a, .limited(1024));
        defer a.free(output);
        try std.testing.expectEqualStrings("durable engine payload", output);
        try std.testing.expect(reopened.checkpointValid());
        reopened.deinit();
    }
}


test "multiple read-only engines share a stable committed view" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/readonly-store", .{tmp.sub_path});
    defer a.free(root);
    const input = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/readonly-input", .{tmp.sub_path});
    defer a.free(input);
    const output = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/readonly-output", .{tmp.sub_path});
    defer a.free(output);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = input, .data = "reader-visible-commit" });
    {
        var writer = try Engine.open(a, std.testing.io, root);
        try writer.putFile("visible", input);
        writer.deinit();
    }
    var reader_a = try Engine.openReadOnly(a, std.testing.io, root);
    defer reader_a.deinit();
    var reader_b = try Engine.openReadOnly(a, std.testing.io, root);
    defer reader_b.deinit();
    try std.testing.expect(reader_a.read_only);
    try std.testing.expect(reader_b.read_only);
    try reader_a.getFile("visible", output);
    const actual = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, output, a, .limited(1024));
    defer a.free(actual);
    try std.testing.expectEqualStrings("reader-visible-commit", actual);
    try std.testing.expectError(error.ReadOnly, reader_a.putFile("blocked", input));
    try std.testing.expectError(error.ReadOnly, reader_b.snapshot("blocked"));
}


test "engine transact publishes a multi-mutation batch as one catalog generation" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/batch-engine", .{tmp.sub_path});
    defer a.free(root);
    {
        var engine = try Engine.open(a, std.testing.io, root);
        try engine.transact(&.{.{ .replace_state = "" }});
        const before = engine.log.committed_transactions;
        try std.testing.expectError(error.InvalidKey, engine.transact(&.{
            .{ .replace_state = "" },
            .{ .put_reference = .{ .key = "../invalid", .digest = @splat('0') } },
        }));
        try std.testing.expectEqual(before, engine.log.committed_transactions);
        try std.testing.expectEqual(@as(usize, 0), engine.catalog.entries.count());

        try engine.transact(&.{
            .{ .replace_state = "" },
            .{ .replace_state = "" },
        });
        try std.testing.expectEqual(@as(usize, 0), engine.catalog.entries.count());
        try std.testing.expectEqual(before + 1, engine.log.committed_transactions);
        try std.testing.expectEqual(@as(u64, 3), engine.log.committed_operations);
        engine.deinit();
    }
    var reopened = try Engine.openReadOnly(a, std.testing.io, root);
    defer reopened.deinit();
    try std.testing.expectEqual(@as(usize, 0), reopened.catalog.entries.count());
}


test "corrupt catalog checkpoint image falls back to authoritative WAL replay" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/corrupt-image-store", .{tmp.sub_path});
    defer a.free(root);
    {
        var engine = try Engine.open(a, std.testing.io, root);
        const digest = try objects.put(a, std.testing.io, root, "authoritative-wal-state");
        try engine.transact(&.{.{ .put_reference = .{ .key = "sample", .digest = digest } }});
        engine.deinit();
    }
    const image_path = try std.fmt.allocPrint(a, "{s}/state/catalog-1.bin", .{root});
    defer a.free(image_path);
    const image = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, image_path, a, .limited(1024 * 1024));
    defer a.free(image);
    try std.testing.expect(image.len > 80);
    image[80] ^= 0x80;
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = image_path, .data = image });

    var recovered = try Engine.open(a, std.testing.io, root);
    defer recovered.deinit();
    const report = try recovered.verifyInventory();
    try std.testing.expectEqual(@as(usize, 1), report.current_references);
    try std.testing.expect(report.checkpoint_image_fallback);
    try std.testing.expectEqual(@as(usize, 0), report.invalid_checkpoint_slots);
}

test "invalid newest checkpoint slot is reported while older slot replays suffix" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/invalid-checkpoint-slot", .{tmp.sub_path});
    defer a.free(root);
    {
        var writer = try Engine.open(a, std.testing.io, root);
        const first = try objects.put(a, std.testing.io, root, "first-checkpoint");
        try writer.transact(&.{.{ .put_reference = .{ .key = "first", .digest = first } }});
        const second = try objects.put(a, std.testing.io, root, "second-checkpoint");
        try writer.transact(&.{.{ .put_reference = .{ .key = "second", .digest = second } }});
        const slot = writer.log.generation % 2;
        const checkpoint_path = try std.fmt.allocPrint(a, "{s}/state/checkpoint-{d}.bin", .{ root, slot });
        defer a.free(checkpoint_path);
        const bytes = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, checkpoint_path, a, .limited(1024 * 1024));
        defer a.free(bytes);
        try std.testing.expect(bytes.len > 0);
        bytes[0] ^= 0x80;
        try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = checkpoint_path, .data = bytes });
        writer.deinit();
    }

    var recovered = try Engine.open(a, std.testing.io, root);
    defer recovered.deinit();
    const report = try recovered.verifyInventory();
    try std.testing.expectEqual(@as(usize, 2), report.current_references);
    try std.testing.expectEqual(@as(u64, 1), report.invalid_checkpoint_slots);
    try std.testing.expect(!report.checkpoint_image_fallback);
    try std.testing.expectEqual(@as(usize, 0), report.missing_objects);
}

test "missing blob reference cannot commit" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/missing-blob", .{tmp.sub_path});
    defer a.free(root);
    var engine = try Engine.open(a, std.testing.io, root);
    defer engine.deinit();
    const before = engine.log.committed_transactions;
    try std.testing.expectError(error.FileNotFound, engine.transact(&.{.{ .put_reference = .{ .key = "missing", .digest = @splat('0') } }}));
    try std.testing.expectError(error.InvalidManifest, engine.transact(&.{.{ .replace_state = "invalid" }}));
    try std.testing.expectError(error.InvalidManifest, engine.transact(&.{.{ .snapshot = .{ .name = "bad", .state = "invalid" } }}));
    try std.testing.expectEqual(before, engine.log.committed_transactions);
}

test "snapshot registry survives checkpoint reopen without manifest files" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/snapshot-registry", .{tmp.sub_path});
    defer a.free(root);
    const digest = blk: {
        var engine = try Engine.open(a, std.testing.io, root);
        defer engine.deinit();
        const d = try objects.put(a, std.testing.io, root, "snapshot-only content");
        try engine.transact(&.{.{ .put_reference = .{ .key = "sample", .digest = d } }});
        try engine.snapshot("saved");
        try engine.transact(&.{.{ .replace_state = "" }});
        break :blk d;
    };
    {
        var reader = try Engine.openReadOnly(a, std.testing.io, root);
        defer reader.deinit();
        try std.testing.expect(reader.registry.entries.contains("saved"));
        try std.testing.expectEqual(@as(usize, 0), try reader.verify());
    }
    var writer = try Engine.open(a, std.testing.io, root);
    defer writer.deinit();
    try writer.restore("saved");
    try std.testing.expectEqual(digest, writer.catalog.find("sample").?);
}

test "nonempty batch and snapshot replacement survive reopen" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/nonempty-batch", .{tmp.sub_path});
    defer a.free(root);
    var first: [64]u8 = undefined;
    var second: [64]u8 = undefined;
    {
        var engine = try Engine.open(a, std.testing.io, root);
        defer engine.deinit();
        first = try objects.put(a, std.testing.io, root, "first");
        second = try objects.put(a, std.testing.io, root, "second");
        try engine.transact(&.{
            .{ .put_reference = .{ .key = "a", .digest = first } },
            .{ .put_reference = .{ .key = "b", .digest = second } },
        });
        try engine.snapshot("saved");
        const before = engine.log.committed_transactions;
        try std.testing.expectError(error.InvalidManifest, engine.transact(&.{
            .{ .put_reference = .{ .key = "a", .digest = second } },
            .{ .replace_state = "invalid" },
        }));
        try std.testing.expectEqual(before, engine.log.committed_transactions);
        try std.testing.expectEqual(first, engine.catalog.find("a").?);
        try engine.transact(&.{.{ .put_reference = .{ .key = "a", .digest = second } }});
        try engine.snapshot("saved");
        try engine.transact(&.{.{ .replace_state = "" }});
    }
    var reopened = try Engine.open(a, std.testing.io, root);
    defer reopened.deinit();
    try reopened.restore("saved");
    try std.testing.expectEqual(second, reopened.catalog.find("a").?);
    try std.testing.expectEqual(second, reopened.catalog.find("b").?);
}

test "inventory distinguishes snapshot reachability from orphan objects" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/inventory", .{tmp.sub_path});
    defer a.free(root);
    var engine = try Engine.open(a, std.testing.io, root);
    defer engine.deinit();
    const digest = try objects.put(a, std.testing.io, root, "reachable");
    _ = try objects.put(a, std.testing.io, root, "orphan");
    try engine.transact(&.{.{ .put_reference = .{ .key = "a", .digest = digest } }});
    try engine.snapshot("saved");
    try engine.transact(&.{.{ .replace_state = "" }});
    const report = try engine.verifyInventory();
    try std.testing.expectEqual(@as(usize, 1), report.unique_reachable);
    try std.testing.expectEqual(@as(usize, 2), report.physical_objects);
    try std.testing.expectEqual(@as(usize, 1), report.orphan_objects);
}

test "inventory reports missing snapshot roots and corrupt orphan objects" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/inventory-snapshot-missing", .{tmp.sub_path});
    defer a.free(root);
    var engine = try Engine.open(a, std.testing.io, root);
    defer engine.deinit();

    const snapshot_digest = try objects.put(a, std.testing.io, root, "snapshot-only-content");
    const orphan_digest = try objects.put(a, std.testing.io, root, "orphan-corrupt-content");
    try engine.transact(&.{.{ .put_reference = .{ .key = "snapshot-key", .digest = snapshot_digest } }});
    try engine.snapshot("saved");
    try engine.transact(&.{.{ .replace_state = "" }});

    const snapshot_path = try objects.objectPath(a, root, &snapshot_digest);
    defer a.free(snapshot_path);
    try std.Io.Dir.cwd().deleteFile(std.testing.io, snapshot_path);

    const orphan_path = try objects.objectPath(a, root, &orphan_digest);
    defer a.free(orphan_path);
    const orphan_file = try std.Io.Dir.cwd().openFile(std.testing.io, orphan_path, .{ .mode = .read_write });
    defer orphan_file.close(std.testing.io);
    try orphan_file.writePositionalAll(std.testing.io, "X", 0);
    try orphan_file.sync(std.testing.io);

    const report = try engine.verifyInventory();
    try std.testing.expectEqual(@as(usize, 0), report.current_references);
    try std.testing.expectEqual(@as(usize, 1), report.unique_reachable);
    try std.testing.expectEqual(@as(usize, 1), report.missing_objects);
    try std.testing.expectEqual(@as(usize, 1), report.orphan_objects);
    try std.testing.expectEqual(@as(usize, 1), report.corrupt_objects);
}

test "inventory reports missing and corrupt referenced objects" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/inventory-diagnostics", .{tmp.sub_path});
    defer a.free(root);
    var engine = try Engine.open(a, std.testing.io, root);
    defer engine.deinit();

    const missing = try objects.put(a, std.testing.io, root, "missing-content");
    const corrupt = try objects.put(a, std.testing.io, root, "corrupt-content");
    try engine.transact(&.{
        .{ .put_reference = .{ .key = "missing", .digest = missing } },
        .{ .put_reference = .{ .key = "corrupt", .digest = corrupt } },
    });

    const missing_path = try objects.objectPath(a, root, &missing);
    defer a.free(missing_path);
    try std.Io.Dir.cwd().deleteFile(std.testing.io, missing_path);

    const corrupt_path = try objects.objectPath(a, root, &corrupt);
    defer a.free(corrupt_path);
    const corrupt_file = try std.Io.Dir.cwd().openFile(std.testing.io, corrupt_path, .{ .mode = .read_write });
    defer corrupt_file.close(std.testing.io);
    try corrupt_file.writePositionalAll(std.testing.io, "X", 0);
    try corrupt_file.sync(std.testing.io);

    const report = try engine.verifyInventory();
    try std.testing.expectEqual(@as(usize, 2), report.current_references);
    try std.testing.expectEqual(@as(usize, 2), report.unique_reachable);
    try std.testing.expectEqual(@as(usize, 1), report.missing_objects);
    try std.testing.expectEqual(@as(usize, 1), report.corrupt_objects);
    try std.testing.expectEqual(@as(usize, 2), report.diagnostic_count);
    var saw_missing = false;
    var saw_corrupt = false;
    for (report.diagnostics[0..report.diagnostic_count]) |diagnostic| {
        if (diagnostic.kind == .missing_object) saw_missing = true;
        if (diagnostic.kind == .corrupt_object) saw_corrupt = true;
    }
    try std.testing.expect(saw_missing);
    try std.testing.expect(saw_corrupt);
}

test "inventory reports invalid checkpoint slots after WAL fallback" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/invalid-checkpoint-slots", .{tmp.sub_path});
    defer a.free(root);

    var writer = try Engine.open(a, std.testing.io, root);
    const digest = try objects.put(a, std.testing.io, root, "checkpoint fallback payload");
    try writer.transact(&.{.{ .put_reference = .{ .key = "sample", .digest = digest } }});
    try writer.log.checkpoint();
    try writer.log.checkpoint();
    writer.deinit();

    for (0..2) |slot| {
        const checkpoint_path = try std.fmt.allocPrint(a, "{s}/state/checkpoint-{d}.bin", .{ root, slot });
        defer a.free(checkpoint_path);
        try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = checkpoint_path, .data = "invalid-checkpoint" });
    }

    var reader = try Engine.openReadOnly(a, std.testing.io, root);
    defer reader.deinit();
    try std.testing.expect(!reader.log.checkpoint_valid);
    const report = try reader.verifyInventory();
    try std.testing.expectEqual(@as(u64, 2), report.invalid_checkpoint_slots);
    try std.testing.expect(!report.recovery_required);
    var invalid_slots: usize = 0;
    for (report.diagnostics[0..report.diagnostic_count]) |diagnostic| {
        if (diagnostic.kind == .invalid_checkpoint_slot) invalid_slots += 1;
    }
    try std.testing.expectEqual(@as(usize, 2), invalid_slots);
    try std.testing.expectEqual(digest, reader.catalog.find("sample").?);
}

test "inventory reports malformed object shards and filenames" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/invalid-object-namespace", .{tmp.sub_path});
    defer a.free(root);
    var engine = try Engine.open(a, std.testing.io, root);
    defer engine.deinit();
    const digest = try objects.put(a, std.testing.io, root, "valid-object");
    try engine.transact(&.{.{ .put_reference = .{ .key = "valid", .digest = digest } }});

    const malformed_shard = try std.fmt.allocPrint(a, "{s}/objects/not-a-shard", .{root});
    defer a.free(malformed_shard);
    try std.Io.Dir.cwd().createDirPath(std.testing.io, malformed_shard);
    const malformed_file = try std.fmt.allocPrint(a, "{s}/objects/{s}/not-a-digest", .{ root, digest[0..2] });
    defer a.free(malformed_file);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = malformed_file, .data = "unexpected" });

    const report = try engine.verifyInventory();
    try std.testing.expectEqual(@as(usize, 1), report.unique_reachable);
    try std.testing.expectEqual(@as(usize, 1), report.physical_objects);
    try std.testing.expectEqual(@as(usize, 2), report.unexpected_entries);
    try std.testing.expectEqual(@as(usize, 0), report.missing_objects);
    try std.testing.expectEqual(@as(usize, 0), report.corrupt_objects);
}

test "inventory rejects symlink object entries without following them" {
    if (@import("builtin").os.tag == .windows) return error.SkipZigTest;
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/inventory-symlink", .{tmp.sub_path});
    defer a.free(root);
    var engine = try Engine.open(a, std.testing.io, root);
    defer engine.deinit();

    const digest = try objects.put(a, std.testing.io, root, "expected-object");
    try engine.transact(&.{.{ .put_reference = .{ .key = "linked", .digest = digest } }});
    const object_path = try objects.objectPath(a, root, &digest);
    defer a.free(object_path);
    try std.Io.Dir.cwd().deleteFile(std.testing.io, object_path);

    const outside_path = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/outside-object", .{tmp.sub_path});
    defer a.free(outside_path);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = outside_path, .data = "expected-object" });
    try std.Io.Dir.cwd().symLink(std.testing.io, outside_path, object_path, .{});
    try std.testing.expectError(error.SymLinkLoop, objects.verify(a, std.testing.io, root, &digest));
    try std.testing.expectError(error.SymLinkLoop, objects.get(a, std.testing.io, root, &digest));
    const export_path = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/symlink-export", .{tmp.sub_path});
    defer a.free(export_path);
    try std.testing.expectError(error.SymLinkLoop, objects.exportFile(a, std.testing.io, root, &digest, export_path));

    const report = try engine.verifyInventory();
    try std.testing.expectEqual(@as(usize, 1), report.missing_objects);
    try std.testing.expectEqual(@as(usize, 1), report.unexpected_entries);
    try std.testing.expectEqual(@as(usize, 0), report.corrupt_objects);
}

test "inventory recognizes Zig atomic temporary basenames" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/inventory-temporary", .{tmp.sub_path});
    defer a.free(root);
    var engine = try Engine.open(a, std.testing.io, root);
    defer engine.deinit();

    const shard = try std.fmt.allocPrint(a, "{s}/objects/ab", .{root});
    defer a.free(shard);
    try std.Io.Dir.cwd().createDirPath(std.testing.io, shard);
    const temporary = try std.fmt.allocPrint(a, "{s}/0123456789abcdef", .{shard});
    defer a.free(temporary);
    const file = try std.Io.Dir.cwd().createFile(std.testing.io, temporary, .{});
    file.close(std.testing.io);

    const report = try engine.verifyInventory();
    try std.testing.expectEqual(@as(usize, 1), report.stale_temporary);
    try std.testing.expectEqual(@as(usize, 0), report.unexpected_entries);
}

test "read-only inventory reports incomplete final transaction without repairing it" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/readonly-incomplete", .{tmp.sub_path});
    defer a.free(root);

    var writer = try Engine.open(a, std.testing.io, root);
    const digest = try objects.put(a, std.testing.io, root, "baseline");
    try writer.transact(&.{.{ .put_reference = .{ .key = "baseline", .digest = digest } }});
    const transaction_id: [16]u8 = @splat(7);
    try writer.log.beginReservedBatch(transaction_id, 1, "partial".len);
    try writer.log.operation("partial");
    const wal_path = try a.dupe(u8, writer.log.current_path);
    defer a.free(wal_path);
    writer.deinit();

    const before = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, wal_path, a, .limited(1024 * 1024));
    defer a.free(before);
    var reader = try Engine.openReadOnly(a, std.testing.io, root);
    const report = try reader.verifyInventory();
    try std.testing.expect(report.recovery_required);
    try std.testing.expectEqual(@as(u64, 1), report.incomplete_transactions);
    reader.deinit();

    const after = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, wal_path, a, .limited(1024 * 1024));
    defer a.free(after);
    try std.testing.expectEqualSlices(u8, before, after);

    var recovered = try Engine.open(a, std.testing.io, root);
    defer recovered.deinit();
    const healthy = try recovered.verifyInventory();
    try std.testing.expect(!healthy.recovery_required);
    try std.testing.expectEqual(@as(u64, 0), healthy.incomplete_transactions);
}

test "read-only inventory reports torn final frame without modifying the WAL" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/readonly-torn-tail", .{tmp.sub_path});
    defer a.free(root);

    var writer = try Engine.open(a, std.testing.io, root);
    const digest = try objects.put(a, std.testing.io, root, "baseline");
    try writer.transact(&.{.{ .put_reference = .{ .key = "baseline", .digest = digest } }});
    try writer.log.backend.writeAt(writer.log.current_path, @intCast(writer.log.offset), "torn");
    const wal_path = try a.dupe(u8, writer.log.current_path);
    defer a.free(wal_path);
    writer.deinit();

    const before = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, wal_path, a, .limited(1024 * 1024));
    defer a.free(before);
    var reader = try Engine.openReadOnly(a, std.testing.io, root);
    const report = try reader.verifyInventory();
    try std.testing.expect(report.recovery_required);
    try std.testing.expectEqual(@as(u64, 0), report.incomplete_transactions);
    reader.deinit();

    const after = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, wal_path, a, .limited(1024 * 1024));
    defer a.free(after);
    try std.testing.expectEqualSlices(u8, before, after);

    var recovered = try Engine.open(a, std.testing.io, root);
    defer recovered.deinit();
    const healthy = try recovered.verifyInventory();
    try std.testing.expect(!healthy.recovery_required);
}

test "verifier detects catalog divergence from authoritative WAL" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/replay-equivalence", .{tmp.sub_path});
    defer a.free(root);
    var engine = try Engine.open(a, std.testing.io, root);
    defer engine.deinit();
    const digest = try objects.put(a, std.testing.io, root, "committed");
    try engine.transact(&.{.{ .put_reference = .{ .key = "a", .digest = digest } }});
    try engine.catalog.put("unexpected", &digest);
    try std.testing.expectError(error.CatalogReplayMismatch, engine.verify());
}


test "integrity report exposes platform directory namespace durability" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/directory-sync-capability", .{tmp.sub_path});
    defer a.free(root);
    var engine = try Engine.open(a, std.testing.io, root);
    defer engine.deinit();
    const report = try engine.verifyInventory();
    try std.testing.expectEqual(durability.directorySyncSupported(), report.directory_sync_supported);
}


test "oversized aggregate mutation input is rejected before payload copies or WAL writes" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/aggregate-budget", .{tmp.sub_path});
    defer a.free(root);
    var engine = try Engine.open(a, std.testing.io, root);
    defer engine.deinit();
    const shared = try a.alloc(u8, 1024 * 1024);
    defer a.free(shared);
    @memset(shared, 0);
    const mutations: [64]Mutation = @splat(.{ .replace_state = shared });
    const before = engine.log.committed_transactions;
    try std.testing.expectError(error.TransactionTooLarge, engine.transact(&mutations));
    try std.testing.expectEqual(before, engine.log.committed_transactions);
    try std.testing.expect(!engine.log.poisoned);
}

test "packed content commits through WAL and survives snapshot restore" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try a.print(".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer a.free(root);
    const input = try a.print("{s}/input", .{root});
    defer a.free(input);
    const output = try a.print("{s}/output", .{root});
    defer a.free(output);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = input, .data = "packed content" });
    {
        var engine = try Engine.open(a, std.testing.io, root);
        defer engine.deinit();
        try engine.putChunkedFile("item", input, .{ .algorithm = .fixed_v1, .min = 2, .avg = 4, .max = 8 }, null);
        try engine.snapshot("first");
        try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = input, .data = "second content" });
        try engine.putFile("item", input);
        try engine.restore("first");
    }
    var reader = try Engine.openReadOnly(a, std.testing.io, root);
    defer reader.deinit();
    try reader.getFile("item", output);
    const bytes = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, output, a, .limited(64));
    defer a.free(bytes);
    try std.testing.expectEqualStrings("packed content", bytes);
    const report = try reader.verifyInventory();
    try std.testing.expectEqual(@as(usize, 1), report.packed_objects);
    try std.testing.expectEqual(@as(usize, 0), report.missing_objects);
    try std.testing.expectEqual(@as(usize, 0), report.corrupt_objects);
    try std.testing.expectEqual(@as(usize, 1), report.orphan_objects);
}


test "versioned revisions commit, retain history and survive checkpoint reopen" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try a.print(".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer a.free(root);
    const input = try a.print("{s}/input", .{root}); defer a.free(input);
    const output = try a.print("{s}/output", .{root}); defer a.free(output);
    const ns = version_event.namespaceId("demo");
    var first: ids.RevisionId = undefined;
    var second: ids.RevisionId = undefined;
    {
        var engine = try Engine.open(a, std.testing.io, root); defer engine.deinit();
        _ = try engine.createNamespace("demo");
        try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = input, .data = "first version" });
        first = try engine.putRevisionFile(ns, "item", input, "meta-a", true);
        _ = try engine.createVersionSnapshot(ns, "saved", null, "snapshot metadata");
        try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = input, .data = "second version" });
        second = try engine.putRevisionFile(ns, "item", input, "meta-b", false);
        try engine.setVersionTag(ns, "release", .{ .revision = second });
        _ = try engine.deleteVersionObject(ns, "item", "");
        try std.testing.expect(engine.versions.head(ns, "item") == null);
        try engine.restoreVersionSnapshot(version_event.snapshotId(ns, "saved"));
        try std.testing.expectEqual(first, engine.versions.head(ns, "item").?.id);
        try std.testing.expectError(error.SnapshotExists, engine.createVersionSnapshot(ns, "saved", null, ""));
        const before = engine.log.committed_transactions;
        const invalid = try version_event.revisionEvent(a, ns, "item", first, .{ .sha256 = @splat(0) }, "");
        defer a.free(invalid);
        try std.testing.expectError(error.RevisionConflict, engine.transactVersions(&.{invalid}));
        try std.testing.expectEqual(before, engine.log.committed_transactions);
    }
    var reader = try Engine.openReadOnly(a, std.testing.io, root); defer reader.deinit();
    try std.testing.expectEqual(first, reader.versions.head(ns, "item").?.id);
    const history = try reader.versions.history(a, version_event.objectId(ns, "item")); defer a.free(history);
    try std.testing.expectEqual(@as(usize, 3), history.len);
    try std.testing.expectEqual(second, history[1]);
    try std.testing.expectEqual(second, reader.versions.resolveTag(ns, "release").?.revision);
    try reader.exportRevision(second, output);
    const bytes = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, output, a, .limited(128)); defer a.free(bytes);
    try std.testing.expectEqualStrings("second version", bytes);
    const report = try reader.verifyInventory();
    try std.testing.expectEqual(@as(usize, 3), report.version_revisions);
    try std.testing.expectEqual(@as(usize, 2), report.unique_reachable);
    try std.testing.expectEqual(@as(usize, 0), report.orphan_objects);
    try std.testing.expectEqual(@as(usize, 0), report.missing_objects);
    try std.testing.expectError(error.ReadOnly, reader.createNamespace("blocked"));
}

test "portable version bundle imports graph atomically and preserves identity" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{}); defer tmp.cleanup();
    const root = try a.print(".zig-cache/tmp/{s}", .{tmp.sub_path}); defer a.free(root);
    const source = try a.print("{s}/source", .{root}); defer a.free(source);
    const target = try a.print("{s}/target", .{root}); defer a.free(target);
    const bundle = try a.print("{s}/bundle", .{root}); defer a.free(bundle);
    const input = try a.print("{s}/input", .{root}); defer a.free(input);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = input, .data = "portable bytes" });
    var original = try Engine.open(a, std.testing.io, source); defer original.deinit();
    const ns = try original.createNamespace("archive");
    const id = try original.putRevisionFile(ns, "doc", input, "opaque", true);
    _ = try original.createVersionSnapshot(ns, "point", null, "");
    try original.exportVersionBundle(bundle);
    try std.testing.expectError(error.BundleNotEmpty, original.exportVersionBundle(bundle));
    {
        var imported = try Engine.open(a, std.testing.io, target); defer imported.deinit();
        try imported.importVersionBundle(bundle);
        try std.testing.expectEqual(id, imported.versions.head(ns, "doc").?.id);
        try std.testing.expectError(error.VersionStateNotEmpty, imported.importVersionBundle(bundle));
    }
    var reader = try Engine.openReadOnly(a, std.testing.io, target); defer reader.deinit();
    try std.testing.expectEqual(id, reader.versions.head(ns, "doc").?.id);
    const expected = try original.versions.encode(); defer a.free(expected);
    const actual = try reader.versions.encode(); defer a.free(actual);
    try std.testing.expectEqualSlices(u8, expected, actual);
    const report = try reader.verifyInventory();
    try std.testing.expectEqual(@as(usize, 0), report.missing_objects);
}

test "version batch rejects invalid second event without publishing first" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{}); defer tmp.cleanup();
    const root = try a.print(".zig-cache/tmp/{s}", .{tmp.sub_path}); defer a.free(root);
    var engine = try Engine.open(a, std.testing.io, root); defer engine.deinit();
    const first = try version_event.namespaceEvent(a, "new"); defer a.free(first);
    const bad = try version_event.revisionEvent(a, version_event.namespaceId("missing"), "item", null, .{ .sha256 = @splat(1) }, ""); defer a.free(bad);
    const before = engine.log.committed_transactions;
    try std.testing.expectError(error.NamespaceNotFound, engine.transactVersions(&.{ first, bad }));
    try std.testing.expectEqual(before, engine.log.committed_transactions);
    try std.testing.expectEqual(@as(usize, 0), engine.versions.namespaces.count());
    const second = try version_event.namespaceEvent(a, "second"); defer a.free(second);
    try engine.transactVersions(&.{ first, second });
    try std.testing.expectEqual(@as(usize, 2), engine.versions.namespaces.count());
    try std.testing.expectEqual(before+1, engine.log.committed_transactions);
}

test "verify detects version projection divergence despite intact journal" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{}); defer tmp.cleanup();
    const root = try a.print(".zig-cache/tmp/{s}", .{tmp.sub_path}); defer a.free(root);
    var engine = try Engine.open(a, std.testing.io, root); defer engine.deinit();
    const ns = try engine.createNamespace("demo");
    const obj = engine.versions.namespaces.getPtr(ns.bytes).?;
    obj.name = "tampered";
    try std.testing.expectError(error.VersionReplayMismatch, engine.verifyInventory());
}


test "explicit derived checkpoint repair rebuilds both slots without new WAL transaction" {
    if (!durability.directorySyncSupported()) return error.SkipZigTest;
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{}); defer tmp.cleanup();
    const root = try a.print(".zig-cache/tmp/{s}", .{tmp.sub_path}); defer a.free(root);
    {
        var engine = try Engine.open(a, std.testing.io, root); defer engine.deinit();
        _ = try engine.createNamespace("repair");
    }
    const checkpoint_path = try a.print("{s}/state/checkpoint-1.bin", .{root}); defer a.free(checkpoint_path);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = checkpoint_path, .data = "corrupt" });
    {
        var engine = try Engine.open(a, std.testing.io, root); defer engine.deinit();
        const before = engine.log.committed_transactions;
        try engine.rebuildDerivedCheckpoints();
        try std.testing.expectEqual(before, engine.log.committed_transactions);
    }
    var reader = try Engine.openReadOnly(a, std.testing.io, root); defer reader.deinit();
    const report = try reader.verifyInventory();
    try std.testing.expectEqual(@as(u64, 0), report.invalid_checkpoint_slots);
    try std.testing.expect(!report.checkpoint_image_fallback);
    try std.testing.expectEqual(@as(usize, 1), report.version_namespaces);
}


test "deferred checkpoint WAL replay preserves both catalog and version state" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{}); defer tmp.cleanup();
    const root = try a.print(".zig-cache/tmp/{s}", .{tmp.sub_path}); defer a.free(root);
    const input = try a.print("{s}/input", .{root}); defer a.free(input);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = input, .data = "checkpoint test" });
    {
        var writer = try Engine.openWithOptions(a, std.testing.io, root, .{ .checkpoint_every_transactions = 0, .reuse_wal_handle = true });
        defer writer.deinit();
        try writer.putFiles(&.{ .{ .key = "a", .path = input }, .{ .key = "b", .path = input } }, false);
        const ns = try writer.createNamespace("demo");
        _ = try writer.putRevisionFile(ns, "item", input, "", false);
        try std.testing.expectEqual(@as(u64, 1), writer.stats.catalog_clones);
        try std.testing.expectEqual(@as(u64, 0), writer.stats.registry_clones);
        try std.testing.expectEqual(@as(u64, 2), writer.stats.version_clones);
        try std.testing.expectEqual(@as(u64, 0), writer.stats.checkpoint_attempts);
        try std.testing.expect(writer.walIoStats().handle_reuses > 0);
        try std.testing.expect(!writer.log.checkpoint_valid);
    }
    {
        var reader = try Engine.openReadOnly(a, std.testing.io, root); defer reader.deinit();
        try std.testing.expectEqual(@as(usize, 2), reader.catalog.entries.count());
        try std.testing.expectEqual(@as(usize, 1), reader.versions.revisions.count());
        const report = try reader.verifyInventory();
        try std.testing.expectEqual(@as(usize, 0), report.missing_objects);
    }
    {
        var writer = try Engine.openWithOptions(a, std.testing.io, root, .{ .checkpoint_every_transactions = 2 });
        defer writer.deinit();
        try writer.checkpointNow();
        _ = try writer.createNamespace("next");
        try std.testing.expectEqual(@as(u64, 1), writer.stats.checkpoint_successes);
        _ = try writer.createNamespace("later");
        try std.testing.expectEqual(@as(u64, 2), writer.stats.checkpoint_successes);
    }
    var reader = try Engine.openReadOnly(a, std.testing.io, root); defer reader.deinit();
    try std.testing.expectEqual(@as(usize, 3), reader.versions.namespaces.count());
    _ = try reader.verifyInventory();
}

test "batch duplicate or missing input cannot publish a partial catalog" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{}); defer tmp.cleanup();
    const root = try a.print(".zig-cache/tmp/{s}", .{tmp.sub_path}); defer a.free(root);
    const input = try a.print("{s}/input", .{root}); defer a.free(input);
    const missing = try a.print("{s}/missing", .{root}); defer a.free(missing);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = input, .data = "one" });
    var writer = try Engine.open(a, std.testing.io, root); defer writer.deinit();
    try std.testing.expectError(error.DuplicateCatalogKey, writer.putFiles(&.{ .{ .key = "a", .path = input }, .{ .key = "a", .path = input } }, false));
    try std.testing.expectError(error.FileNotFound, writer.putFiles(&.{ .{ .key = "a", .path = input }, .{ .key = "b", .path = missing } }, false));
    try std.testing.expectEqual(@as(usize, 0), writer.catalog.entries.count());
    try std.testing.expectEqual(@as(u64, 0), writer.log.committed_transactions);
    try std.testing.expect(!writer.log.poisoned);
}

test "strict range detects corruption outside returned interval" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{}); defer tmp.cleanup();
    const root = try a.print(".zig-cache/tmp/{s}", .{tmp.sub_path}); defer a.free(root);
    var writer = try Engine.open(a, std.testing.io, root); defer writer.deinit();
    const hex = try objects.put(a, std.testing.io, root, "abcdef");
    const id = try ids.BlobId.fromHex(&hex);
    const bytes = try writer.readBlobRange(id, 1, 2, .full_blob); defer a.free(bytes);
    try std.testing.expectEqualStrings("bc", bytes);
    const path = try objects.objectPath(a, root, &hex); defer a.free(path);
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = path, .data = "abcdeg" });
    try std.testing.expectError(error.IntegrityCheckFailed, writer.readBlobRange(id, 1, 2, .full_blob));
    try std.testing.expectError(error.IntegrityCheckFailed, writer.readBlobRange(id, 0, 0, .full_blob));
}


test "shadow version checkpoint compares prefix and suffix without altering live recovery" {
    if (!durability.directorySyncSupported()) return error.SkipZigTest;
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{}); defer tmp.cleanup();
    const root = try a.print(".zig-cache/tmp/{s}", .{tmp.sub_path}); defer a.free(root);
    const path = try a.print("{s}/state/{s}", .{ root, version_checkpoint.filename }); defer a.free(path);
    var anchor: version_checkpoint.Anchor = undefined;
    {
        var writer = try Engine.openWithOptions(a, std.testing.io, root, .{ .checkpoint_every_transactions = 0 });
        defer writer.deinit();
        try std.testing.expectEqual(version_checkpoint.Status.no_anchor, (try writer.inspectVersionCheckpoint()).status);
        _ = try writer.createNamespace("base");
        const before = writer.log.committed_transactions;
        const created = try writer.createVersionCheckpoint();
        try std.testing.expectEqual(version_checkpoint.Status.matched, created.status);
        try std.testing.expectEqual(before, writer.log.committed_transactions);
        anchor = created.anchor.?;
        _ = try writer.createNamespace("suffix");
        const compared = try writer.inspectVersionCheckpoint();
        try std.testing.expectEqual(version_checkpoint.Status.matched, compared.status);
        try std.testing.expectEqual(@as(u64, 1), compared.suffix_operations);
        try std.testing.expectEqual(@as(usize, 2), compared.final_events);
        try std.testing.expectEqual(@as(usize, 2), writer.versions.namespaces.count());
        try std.testing.expectEqual(@as(u64, 2), writer.log.committed_transactions);
    }
    {
        var reader = try Engine.openReadOnly(a, std.testing.io, root); defer reader.deinit();
        try std.testing.expectEqual(version_checkpoint.Status.matched, (try reader.inspectVersionCheckpoint()).status);
        try std.testing.expectEqual(@as(usize, 2), reader.versions.namespaces.count());
        try std.testing.expectEqual(@as(usize, 0), (try reader.verifyInventory()).unexpected_entries);
        try std.testing.expectError(error.ReadOnly, reader.createVersionCheckpoint());
    }
    // A self-consistent image with the correct WAL anchor but wrong projection
    // must not be trusted, even if its hashes and event counts are valid.
    {
        var wrong = version.State.init(a); defer wrong.deinit();
        const event = try version_event.namespaceEvent(a, "wrong"); defer a.free(event);
        try wrong.apply(event);
        const bytes = try version_checkpoint.encode(a, anchor, &wrong); defer a.free(bytes);
        try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = path, .data = bytes });
        var reader = try Engine.openReadOnly(a, std.testing.io, root); defer reader.deinit();
        try std.testing.expectEqual(version_checkpoint.Status.prefix_mismatch, (try reader.inspectVersionCheckpoint()).status);
        try std.testing.expect(reader.versions.namespaces.contains(version_event.namespaceId("base").bytes));
        try std.testing.expect(!reader.versions.namespaces.contains(version_event.namespaceId("wrong").bytes));
    }
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = path, .data = "truncated" });
    {
        var reader = try Engine.openReadOnly(a, std.testing.io, root); defer reader.deinit();
        try std.testing.expectEqual(version_checkpoint.Status.invalid, (try reader.inspectVersionCheckpoint()).status);
        try std.testing.expectEqual(@as(usize, 2), reader.versions.namespaces.count());
    }
    try std.Io.Dir.cwd().deleteFile(std.testing.io, path);
    {
        var reader = try Engine.openReadOnly(a, std.testing.io, root); defer reader.deinit();
        try std.testing.expectEqual(version_checkpoint.Status.missing, (try reader.inspectVersionCheckpoint()).status);
        try std.testing.expectEqual(@as(usize, 2), reader.versions.namespaces.count());
    }
    {
        var writer = try Engine.open(a, std.testing.io, root); defer writer.deinit();
        _ = try writer.createVersionCheckpoint();
        _ = try writer.createNamespace("new-anchor");
        try std.testing.expectEqual(version_checkpoint.Status.stale, (try writer.inspectVersionCheckpoint()).status);
    }
    var reader = try Engine.openReadOnly(a, std.testing.io, root); defer reader.deinit();
    try std.testing.expectEqual(@as(usize, 3), reader.versions.namespaces.count());
}

test "empty WAL anchor can shadow replay first version transaction" {
    if (!durability.directorySyncSupported()) return error.SkipZigTest;
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{}); defer tmp.cleanup();
    const root = try a.print(".zig-cache/tmp/{s}", .{tmp.sub_path}); defer a.free(root);
    var writer = try Engine.openWithOptions(a, std.testing.io, root, .{ .checkpoint_every_transactions = 0 });
    defer writer.deinit();
    const first = try writer.createVersionCheckpoint();
    try std.testing.expectEqual(version_checkpoint.Status.matched, first.status);
    try std.testing.expectEqual(@as(u64, 0), first.anchor.?.sequence);
    _ = try writer.createNamespace("first");
    const second = try writer.inspectVersionCheckpoint();
    try std.testing.expectEqual(version_checkpoint.Status.matched, second.status);
    try std.testing.expectEqual(@as(u64, 1), second.suffix_operations);
}


test "checked engine shutdown preserves active writer and permits retry" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try a.print(".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer a.free(root);
    var engine = try Engine.open(a, std.testing.io, root);
    var opened = true;
    defer if (opened) engine.deinit();
    {
        const store = try engine.contentStore(true);
        var writer = try store.beginWrite(.{});
        defer writer.deinit();
        try std.testing.expectError(error.WriterBusy, engine.close());
        engine.clearContentCache();
        try writer.write("still alive");
        _ = try writer.finish();
    }
    try engine.close();
    opened = false;
}
