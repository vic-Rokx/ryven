const std = @import("std");
const builtin = @import("builtin");
// Basic minimal vapor build.zig setup
pub fn build(b: *std.Build) void {
    var generator: std.Build.Step.Run = undefined;
    const generate = b.option(bool, "generate", "Generate HTML") orelse false;
    const static = b.option(bool, "static", "Statically link the wasm module") orelse false;
    const atomic = b.option(bool, "atomic", "Atomically link the wasm module") orelse false;

    const wasm_target = b.standardTargetOptions(.{
        .default_target = .{ .cpu_arch = .wasm32, .os_tag = .wasi },
    });

    const optimize = b.standardOptimizeOption(.{});

    // Create a module for your config file
    const user_config_module = b.addModule("user_config", .{
        .root_source_file = b.path("src/config.zig"),
        .target = wasm_target,
        .optimize = optimize,
    });

    const vapor_dep = b.dependency("vapor", .{
        .target = wasm_target,
        .optimize = optimize,
        .static = static,
        .atomic = atomic,
    });

    // 2. Link it to your executable
    const vapor_module = vapor_dep.module("vapor");
    vapor_module.addImport("user_config", user_config_module);

    // vapor_module.addImport("user_config", user_config_module);
    vapor_module.addImport("vapor", vapor_module);

    // ADD THIS: Create a theme module that has access tovapor
    const theme_module = b.addModule("theme", .{
        .root_source_file = b.path("src/Theme.zig"),
        .target = wasm_target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "vapor", .module = vapor_module },
        },
    });

    vapor_module.addImport("theme", theme_module);

    const vaporize = b.dependency("vaporize", .{
        .target = wasm_target,
        .optimize = optimize,
    });
    const vaporize_module = vaporize.module("vaporize");
    vaporize_module.addImport("vapor", vapor_module);

    // We will also create a module for our other entry point, 'main.zig'.
    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = wasm_target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "vapor", .module = vapor_module },
            .{ .name = "theme", .module = theme_module }, // ADD THIS
            .{ .name = "user_config", .module = user_config_module },
            .{ .name = "vaporize", .module = vaporize_module },
        },
    });

    const exe = b.addExecutable(.{
        .name = "vapor",
        .root_module = exe_mod,
    });

    exe.stack_size = 4 * 1024 * 1024;

    if (generate) {
        exe.step.dependOn(&generator.step);
    }

    exe.rdynamic = true;
    exe.root_module.strip = false;

    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);

    run_cmd.step.dependOn(b.getInstallStep());

    if (b.args) |args| {
        run_cmd.addArgs(args);
    }

    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);
}
