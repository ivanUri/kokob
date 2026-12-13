const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const options = b.addOptions();
    const zstd = b.option(bool, "zstd", "Link system libzstd for optional compressed packs") orelse false;
    options.addOption(bool, "zstd", zstd);
    options.addOption(bool, "crash_hooks", b.option(bool, "crash-hooks", "Enable Linux test-only crash hooks") orelse false);

    const sdk = b.addModule("kokob", .{
        .root_source_file = b.path("src/kokob.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = target.result.os.tag == .linux or target.result.os.tag == .macos or target.result.os.tag == .freebsd,
    });
    sdk.addOptions("build_options", options);
    if (zstd) sdk.linkSystemLibrary("zstd", .{});
    if (b.option(bool, "c-abi", "Build optional static identity helper C ABI") orelse false) {
        const lib = b.addLibrary(.{
            .name = "kokob_identity",
            .linkage = .static,
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/c_api.zig"),
                .target = target,
                .optimize = optimize,
                .link_libc = true,
            }),
        });
        b.installArtifact(lib);
        b.installFile("include/kokob.h", "include/kokob.h");
    }
    const example = b.addExecutable(.{
        .name = "kokob-example",
        .root_module = b.createModule(.{ .root_source_file = b.path("examples/basic.zig"), .target = target, .optimize = optimize }),
    });
    example.root_module.addImport("kokob", sdk);
    const example_run = b.addRunArtifact(example);
    example_run.addPassthruArgs();
    b.step("example", "Run Zig SDK example").dependOn(&example_run.step);

    for ([_]struct { name: []const u8, path: []const u8, step: []const u8 }{
        .{ .name = "kokob-artifact-example", .path = "examples/artifact.zig", .step = "example-artifact" },
        .{ .name = "kokob-state-example", .path = "examples/state.zig", .step = "example-state" },
    }) |item| {
        const app = b.addExecutable(.{ .name = item.name, .root_module = b.createModule(.{ .root_source_file = b.path(item.path), .target = target, .optimize = optimize }) });
        app.root_module.addImport("kokob", sdk);
        const run = b.addRunArtifact(app);
        run.addPassthruArgs();
        b.step(item.step, "Run application SDK example").dependOn(&run.step);
    }

    const perf = b.addExecutable(.{ .name = "kokob-perf", .root_module = b.createModule(.{ .root_source_file = b.path("examples/performance.zig"), .target = target, .optimize = optimize }) });
    perf.root_module.addImport("kokob", sdk);
    const perf_install = b.addInstallArtifact(perf, .{});
    b.step("perf", "Build native SDK benchmark").dependOn(&perf_install.step);

    const metadata_bench = b.addExecutable(.{
        .name = "kokob-metadata-bench",
        .root_module = b.createModule(.{ .root_source_file = b.path("examples/metadata_benchmark.zig"), .target = target, .optimize = optimize }),
    });
    metadata_bench.root_module.addImport("kokob", sdk);
    const metadata_bench_install = b.addInstallArtifact(metadata_bench, .{});
    b.step("metadata-bench", "Run isolated metadata clone benchmark").dependOn(&metadata_bench_install.step);

    const metadata_research_bench = b.addExecutable(.{
        .name = "kokob-metadata-research-bench",
        .root_module = b.createModule(.{ .root_source_file = b.path("examples/metadata_research_benchmark.zig"), .target = target, .optimize = optimize }),
    });
    const metadata_reclamation = b.createModule(.{
        .root_source_file = b.path("src/research/metadata_reclamation.zig"),
        .target = target,
        .optimize = optimize,
    });
    metadata_research_bench.root_module.addImport("metadata_reclamation", metadata_reclamation);
    const incremental_metadata = b.createModule(.{
        .root_source_file = b.path("src/research/incremental_metadata.zig"),
        .target = target,
        .optimize = optimize,
    });
    incremental_metadata.addImport("metadata_reclamation", metadata_reclamation);
    metadata_research_bench.root_module.addImport("incremental_metadata", incremental_metadata);
    const metadata_research_bench_install = b.addInstallArtifact(metadata_research_bench, .{});
    b.step("metadata-research-bench", "Run research-only metadata reclamation comparison").dependOn(&metadata_research_bench_install.step);

    const research_bench_module = b.createModule(.{
        .root_source_file = b.path("src/research/delta_benchmark.zig"),
        .target = target,
        .optimize = optimize,
    });
    research_bench_module.addImport("chunker", b.createModule(.{
        .root_source_file = b.path("src/storage/chunker.zig"),
        .target = target,
        .optimize = optimize,
    }));
    const research_bench = b.addExecutable(.{
        .name = "kokob-se-bench",
        .root_module = research_bench_module,
    });
    const research_bench_install = b.addInstallArtifact(research_bench, .{});
    b.step("se-bench", "Build standalone SE11/SE12 research benchmark").dependOn(&research_bench_install.step);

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

    const architecture = b.addExecutable(.{
        .name = "kokob-architecture",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/architecture.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const architecture_run = b.addRunArtifact(architecture);
    const architecture_step = b.step("architecture", "Run the native architecture boundary guard");
    architecture_step.dependOn(&architecture_run.step);

    const verifier = b.addExecutable(.{
        .name = "kokob-verify",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/verify.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const verifier_install = b.addInstallArtifact(verifier, .{});
    b.step("verify", "Run the native correctness verification profile").dependOn(&verifier_install.step);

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
