const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const reverb = b.dependency("reverb", .{
        .target = target,
        .optimize = optimize,
    });
    // Pins the same reverb as this package, so both share its `Context`.
    const reverb_auth = b.dependency("reverb_auth", .{
        .target = target,
        .optimize = optimize,
    });
    const pg_orm = b.dependency("pg_orm", .{
        .target = target,
        .optimize = optimize,
    });
    const reverb_errors = b.dependency("reverb_errors", .{
        .target = target,
        .optimize = optimize,
    });
    const imports: []const std.Build.Module.Import = &.{
        .{ .name = "reverb", .module = reverb.module("reverb") },
        .{ .name = "reverb_auth", .module = reverb_auth.module("reverb_auth") },
        .{ .name = "pg_orm", .module = pg_orm.module("pg_orm") },
        .{ .name = "reverb_errors", .module = reverb_errors.module("reverb_errors") },
    };

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = imports,
    });

    const exe = b.addExecutable(.{
        .name = "ryven-backend",
        .root_module = exe_mod,
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_cmd.addArgs(args);
    const run_step = b.step("run", "Run the backend");
    run_step.dependOn(&run_cmd.step);

    // Sample reports for the `/errors` page; see src/seed_errors.zig.
    const seed = b.addExecutable(.{
        .name = "ryven-seed-errors",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/seed_errors.zig"),
            .target = target,
            .optimize = optimize,
            .imports = imports,
        }),
    });
    b.installArtifact(seed);
    const run_seed = b.addRunArtifact(seed);
    const seed_step = b.step("seed-errors", "Fill DATABASE_URL's error tables with sample reports");
    seed_step.dependOn(&run_seed.step);

    const tests = b.addTest(.{ .root_module = exe_mod });
    const run_tests = b.addRunArtifact(tests);
    // The test database is an input the cache cannot see.
    run_tests.has_side_effects = true;
    const test_step = b.step("test", "Run the tests");
    test_step.dependOn(&run_tests.step);
}
