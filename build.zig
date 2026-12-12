const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const options = b.addOptions();
    const zstd = b.option(bool, "zstd", "Link system libzstd for optional compressed packs") orelse false;
    options.addOption(bool, "zstd", zstd);
    options.addOption(bool, "crash_hooks", b.option(bool, "crash-hooks", "Enable Linux test-only crash hooks") orelse false);

    const exe = b.addExecutable(.{
        .name = "kokob",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = target.result.os.tag == .linux or target.result.os.tag == .macos or target.result.os.tag == .freebsd,
        }),
    });
    exe.root_module.addOptions("build_options", options);
    if (zstd) exe.root_module.linkSystemLibrary("zstd", .{});
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.addPassthruArgs();
    const run_step = b.step("run", "Run KokoB");
    run_step.dependOn(&run_cmd.step);

    const unit_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = target.result.os.tag == .linux or target.result.os.tag == .macos or target.result.os.tag == .freebsd,
        }),
    });
    unit_tests.root_module.addOptions("build_options", options);
    if (zstd) unit_tests.root_module.linkSystemLibrary("zstd", .{});
    const test_run = b.addRunArtifact(unit_tests);
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&test_run.step);
}
