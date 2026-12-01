const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    // The built frontend, served by the backend itself: one binary for the
    // dashboard and its API. The root build.zig's `ryven` step passes it.
    // Without it, the backend is the API alone.
    const site_dir = b.option(std.Build.LazyPath, "site", "A built frontend to serve: template.html, assets/, bundle.min.js and zig-out/bin/vapor.wasm");
    // What `ryven version` says, and what `ryven upgrade` compares with
    // the latest release. The release workflow sets it from the tag.
    const version = b.option([]const u8, "version", "ryven's version, such as 0.7.0 (default: dev)") orelse "dev";
    const build_options = b.addOptions();
    build_options.addOption([]const u8, "version", version);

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
    const site = if (site_dir) |dir| blk: {
        const embed = b.addRunArtifact(b.addExecutable(.{
            .name = "embed_site",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tools/embed_site.zig"),
                .target = b.graph.host,
            }),
        }));
        embed.addDirectoryArg(dir);
        const out = embed.addOutputDirectoryArg("site");
        break :blk b.createModule(.{ .root_source_file = out.path(b, "site.zig") });
    } else b.createModule(.{
        .root_source_file = b.addWriteFiles().add("site.zig",
            \\pub const File = struct { path: []const u8, content_type: []const u8, body: []const u8 };
            \\pub const files = [_]File{};
            \\
        ),
    });

    const imports: []const std.Build.Module.Import = &.{
        .{ .name = "site", .module = site },
        .{ .name = "build_options", .module = build_options.createModule() },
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
        // With the site in it, it is all of ryven.
        .name = if (site_dir != null) "ryven" else "ryven-backend",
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
