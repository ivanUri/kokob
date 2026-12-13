const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const dep = b.dependency("kokob", .{ .target = target, .optimize = optimize });
    const exe = b.addExecutable(.{
        .name = "bstate-native",
        .root_module = b.createModule(.{
            .root_source_file = b.path("native.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    exe.root_module.addImport("kokob", dep.module("kokob"));
    b.installArtifact(exe);
    const runtime = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    if (target.result.os.tag == .linux) {
        runtime.link_libc = true;
        runtime.addCSourceFile(.{ .file = b.path("src/platform/rollback.c"), .flags = &.{"-D_FILE_OFFSET_BITS=64"} });
    }
    runtime.addImport("kokob", dep.module("kokob"));
    b.installArtifact(b.addExecutable(.{ .name = "bstate", .root_module = runtime }));

    const mcp = b.createModule(.{
        .root_source_file = b.path("src/mcp.zig"),
        .target = target,
        .optimize = optimize,
    });
    mcp.addImport("kokob", dep.module("kokob"));
    b.installArtifact(b.addExecutable(.{ .name = "bstate-mcp", .root_module = mcp }));

    const session_module = b.createModule(.{
        .root_source_file = b.path("src/session.zig"),
        .target = target,
        .optimize = optimize,
    });
    session_module.addImport("kokob", dep.module("kokob"));
    b.installArtifact(b.addExecutable(.{ .name = "bstate-session", .root_module = session_module }));

    const codex_module = b.createModule(.{
        .root_source_file = b.path("src/codex.zig"),
        .target = target,
        .optimize = optimize,
    });
    codex_module.addImport("kokob", dep.module("kokob"));
    b.installArtifact(b.addExecutable(.{ .name = "bstate-codex", .root_module = codex_module }));

    const agent_module = b.createModule(.{
        .root_source_file = b.path("src/agent.zig"),
        .target = target,
        .optimize = optimize,
    });
    agent_module.addImport("kokob", dep.module("kokob"));
    b.installArtifact(b.addExecutable(.{ .name = "bstate-agent", .root_module = agent_module }));

    const benchmark_module = b.createModule(.{
        .root_source_file = b.path("src/benchmark.zig"),
        .target = target,
        .optimize = optimize,
    });
    benchmark_module.addImport("kokob", dep.module("kokob"));
    b.installArtifact(b.addExecutable(.{ .name = "bstate-benchmark", .root_module = benchmark_module }));

    const longrun_module = b.createModule(.{
        .root_source_file = b.path("src/longrun.zig"),
        .target = target,
        .optimize = optimize,
    });
    longrun_module.addImport("kokob", dep.module("kokob"));
    b.installArtifact(b.addExecutable(.{ .name = "bstate-longrun", .root_module = longrun_module }));
    if (b.option(bool, "fuse", "Build Linux libfuse3 mount backend") orelse false) {
        if (target.result.os.tag != .linux) @panic("FUSE backend requires Linux");
        const mount = b.createModule(.{
            .root_source_file = b.path("src/mount.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        });
        mount.addCSourceFile(.{ .file = b.path("src/platform/linux.c"), .flags = &.{"-D_FILE_OFFSET_BITS=64"} });
        mount.addCSourceFile(.{ .file = b.path("src/platform/staging.c"), .flags = &.{"-D_FILE_OFFSET_BITS=64"} });
        mount.addImport("kokob", dep.module("kokob"));
        mount.linkSystemLibrary("fuse3", .{});
        b.installArtifact(b.addExecutable(.{ .name = "bstate-mount", .root_module = mount }));
    }
    const test_module = b.createModule(.{
        .root_source_file = b.path("src/runtime.zig"),
        .target = target,
        .optimize = optimize,
    });
    test_module.addImport("kokob", dep.module("kokob"));
    const tests = b.addTest(.{ .root_module = test_module });
    b.step("test", "Run native runtime tests").dependOn(&b.addRunArtifact(tests).step);
}
