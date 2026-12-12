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
    runtime.addImport("kokob", dep.module("kokob"));
    b.installArtifact(b.addExecutable(.{ .name = "bstate", .root_module = runtime }));
    const test_module = b.createModule(.{
        .root_source_file = b.path("src/runtime.zig"),
        .target = target,
        .optimize = optimize,
    });
    test_module.addImport("kokob", dep.module("kokob"));
    const tests = b.addTest(.{ .root_module = test_module });
    b.step("test", "Run native runtime tests").dependOn(&b.addRunArtifact(tests).step);
}
