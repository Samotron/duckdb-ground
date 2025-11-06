const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // WMS Client Module
    const wms_module = b.addModule("wms", .{
        .root_source_file = b.path("client.zig"),
        .target = target,
        .optimize = optimize,
    });

    // PNG Decoder Module
    const png_module = b.addModule("png", .{
        .root_source_file = b.path("png.zig"),
        .target = target,
        .optimize = optimize,
    });
    png_module.addImport("wms", wms_module);

    // WMS Vectorization Module
    const vectorize_module = b.addModule("vectorize", .{
        .root_source_file = b.path("vectorize.zig"),
        .target = target,
        .optimize = optimize,
    });
    vectorize_module.addImport("wms", wms_module);
    vectorize_module.addImport("png", png_module);

    // Feature Info Parser Module
    const feature_info_module = b.addModule("feature_info", .{
        .root_source_file = b.path("feature_info.zig"),
        .target = target,
        .optimize = optimize,
    });

    // Example executable
    const example = b.addExecutable(.{
        .name = "wms-example",
        .root_source_file = b.path("example.zig"),
        .target = target,
        .optimize = optimize,
    });
    example.root_module.addImport("wms", wms_module);
    example.root_module.addImport("vectorize", vectorize_module);
    example.root_module.addImport("png", png_module);
    example.root_module.addImport("feature_info", feature_info_module);

    const example_install = b.addInstallArtifact(example, .{});
    const example_step = b.step("example", "Build and install the WMS example");
    example_step.dependOn(&example_install.step);

    // Run example
    const run_example = b.addRunArtifact(example);
    run_example.step.dependOn(&example_install.step);
    if (b.args) |args| {
        run_example.addArgs(args);
    }

    const run_step = b.step("run", "Run the WMS example");
    run_step.dependOn(&run_example.step);

    // End-to-end workflow example
    const e2e_example = b.addExecutable(.{
        .name = "wms-e2e",
        .root_source_file = b.path("end_to_end_example.zig"),
        .target = target,
        .optimize = optimize,
    });
    e2e_example.root_module.addImport("wms", wms_module);
    e2e_example.root_module.addImport("vectorize", vectorize_module);
    e2e_example.root_module.addImport("png", png_module);
    e2e_example.root_module.addImport("feature_info", feature_info_module);

    const e2e_install = b.addInstallArtifact(e2e_example, .{});
    const e2e_step = b.step("e2e", "Build and install the end-to-end workflow example");
    e2e_step.dependOn(&e2e_install.step);

    const run_e2e = b.addRunArtifact(e2e_example);
    run_e2e.step.dependOn(&e2e_install.step);
    if (b.args) |args| {
        run_e2e.addArgs(args);
    }

    const run_e2e_step = b.step("run-e2e", "Run the end-to-end workflow example");
    run_e2e_step.dependOn(&run_e2e.step);

    // Performance benchmark
    const benchmark = b.addExecutable(.{
        .name = "wms-benchmark",
        .root_source_file = b.path("benchmark.zig"),
        .target = target,
        .optimize = .ReleaseFast, // Use release mode for benchmarks
    });
    benchmark.root_module.addImport("wms", wms_module);
    benchmark.root_module.addImport("vectorize", vectorize_module);
    benchmark.root_module.addImport("png", png_module);

    const benchmark_install = b.addInstallArtifact(benchmark, .{});
    const benchmark_step = b.step("benchmark", "Build and install the performance benchmark");
    benchmark_step.dependOn(&benchmark_install.step);

    const run_benchmark = b.addRunArtifact(benchmark);
    run_benchmark.step.dependOn(&benchmark_install.step);

    const run_benchmark_step = b.step("run-benchmark", "Run the performance benchmark");
    run_benchmark_step.dependOn(&run_benchmark.step);

    // Tests
    const client_tests = b.addTest(.{
        .name = "client-tests",
        .root_source_file = b.path("client.zig"),
        .target = target,
        .optimize = optimize,
    });

    const vectorize_tests = b.addTest(.{
        .name = "vectorize-tests",
        .root_source_file = b.path("vectorize.zig"),
        .target = target,
        .optimize = optimize,
    });
    vectorize_tests.root_module.addImport("wms", wms_module);
    vectorize_tests.root_module.addImport("png", png_module);

    const png_tests = b.addTest(.{
        .name = "png-tests",
        .root_source_file = b.path("png.zig"),
        .target = target,
        .optimize = optimize,
    });
    png_tests.root_module.addImport("wms", wms_module);

    const feature_info_tests = b.addTest(.{
        .name = "feature-info-tests",
        .root_source_file = b.path("feature_info.zig"),
        .target = target,
        .optimize = optimize,
    });

    const integration_tests = b.addTest(.{
        .name = "integration-tests",
        .root_source_file = b.path("test_integration.zig"),
        .target = target,
        .optimize = optimize,
    });
    integration_tests.root_module.addImport("wms", wms_module);
    integration_tests.root_module.addImport("vectorize", vectorize_module);
    integration_tests.root_module.addImport("png", png_module);

    const run_client_tests = b.addRunArtifact(client_tests);
    const run_vectorize_tests = b.addRunArtifact(vectorize_tests);
    const run_png_tests = b.addRunArtifact(png_tests);
    const run_feature_info_tests = b.addRunArtifact(feature_info_tests);
    const run_integration_tests = b.addRunArtifact(integration_tests);

    const test_step = b.step("test", "Run all WMS tests");
    test_step.dependOn(&run_client_tests.step);
    test_step.dependOn(&run_vectorize_tests.step);
    test_step.dependOn(&run_png_tests.step);
    test_step.dependOn(&run_feature_info_tests.step);
    test_step.dependOn(&run_integration_tests.step);
}
