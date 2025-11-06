const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    
    // Create executable for testing the parser
    const exe = b.addExecutable(.{
        .name = "ags_test",
        .root_source_file = b.path("main.zig"),
        .target = target,
        .optimize = optimize,
    });
    
    b.installArtifact(exe);
    
    // Create run step
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    
    if (b.args) |args| {
        run_cmd.addArgs(args);
    }
    
    const run_step = b.step("run", "Run the AGS parser test");
    run_step.dependOn(&run_cmd.step);
    
    // Create executable for C API demo
    const c_api_demo = b.addExecutable(.{
        .name = "c_api_demo",
        .root_source_file = b.path("c_api_demo.zig"),
        .target = target,
        .optimize = optimize,
    });
    
    b.installArtifact(c_api_demo);
    
    // Create run step for C API demo
    const run_c_api_demo = b.addRunArtifact(c_api_demo);
    run_c_api_demo.step.dependOn(b.getInstallStep());
    
    if (b.args) |args| {
        run_c_api_demo.addArgs(args);
    }
    
    const run_c_api_step = b.step("demo", "Run the C API demo");
    run_c_api_step.dependOn(&run_c_api_demo.step);
}
