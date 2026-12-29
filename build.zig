const std = @import("std");
const vapor_build = @import("vapor");

fn generateHtml(
    b: *std.Build,
    static: bool,
    atomic: bool,
    build_options_module: *std.Build.Module,
) *std.Build.Step {
    const target = b.graph.host;

    const optimize = std.lang.Optimize.debug;

    // ---------------------
    //  Local modules
    // ---------------------
    const config_module = b.addModule("config", .{
        .root_source_file = b.path("src/config.zig"),
        .optimize = optimize,
    });

    // ---------------------
    //  Dependencies
    // ---------------------

    // Vapor — core framework
    const vapor_dep = b.dependency("vapor", .{
        .target = target,
        .optimize = optimize,
        .static = static,
        .atomic = atomic,
    });
    const vapor_module = vapor_dep.module("vapor");
    vapor_module.addImport("config", config_module);

    // Theme — styling layer (depends on vapor)
    const theme_module = b.addModule("theme", .{
        .root_source_file = b.path("src/Theme.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "vapor", .module = vapor_module },
        },
    });
    vapor_module.addImport("theme", theme_module);

    // Vaporize — utility layer (depends on vapor)
    const vaporize_dep = b.dependency("vaporize", .{
        .target = target,
        .optimize = optimize,
    });
    const vaporize_module = vaporize_dep.module("vaporize");
    vaporize_module.addImport("vapor", vapor_module);

    // Opaque UI — component library (depends on vapor, theme, config)
    const opaque_ui_dep = b.dependency("opaque_ui", .{
        .target = target,
        .optimize = optimize,
    });
    const opaque_ui_module = opaque_ui_dep.module("opaque_ui");
    opaque_ui_module.addImport("vapor", vapor_module);
    opaque_ui_module.addImport("theme", theme_module);
    opaque_ui_module.addImport("config", config_module);

    const generator_mod = b.createModule(.{
        .root_source_file = b.path("src/generator.zig"),
        .target = target,
        .optimize = .debug,
        // The generator runs natively and vapor's SSR path uses the C
        // allocator. macOS links libc implicitly; Linux does not.
        .link_libc = true,
        .imports = &.{
            .{ .name = "vapor", .module = vapor_module },
            .{ .name = "theme", .module = theme_module }, // ADD THIS
            .{ .name = "config", .module = config_module },
            .{ .name = "vaporize", .module = vaporize_module },
            .{ .name = "opaque-ui", .module = opaque_ui_module },
            .{ .name = "build_options", .module = build_options_module },
            .{ .name = "keystone", .module = vapor_dep.module("keystone") },
        },
    });

    const generator_exe = b.addExecutable(.{
        .name = "generator",
        .root_module = generator_mod,
    });

    const run = b.addRunArtifact(generator_exe);
    return &run.step;
}

/// The vapor app as a wasm module, and the vapor dependency its runtime
/// comes from.
const App = struct {
    exe: *std.Build.Step.Compile,
    vapor_dep: *std.Build.Dependency,
    imports: []const std.Build.Module.Import,
};

const AppOptions = struct {
    target: std.Build.ResolvedTarget,
    optimize: std.lang.Optimize,
    static: bool,
    atomic: bool,
    backend_base_url: []const u8,
    google_client_id: []const u8,
};

fn addApp(b: *std.Build, options: AppOptions) App {
    const target = options.target;
    const optimize = options.optimize;

    const build_options = b.addOptions();
    build_options.addOption([]const u8, "backend_base_url", options.backend_base_url);
    build_options.addOption([]const u8, "google_client_id", options.google_client_id);
    const build_options_module = build_options.createModule();

    // ---------------------
    //  Dependencies
    // ---------------------

    // Vapor — core framework. Two apps with the same target and mode get
    // the same vapor module, so they share what is injected into it.
    const vapor_dep = b.dependency("vapor", .{
        .target = target,
        .optimize = optimize,
        .static = options.static,
        .atomic = options.atomic,
    });
    const vapor_module = vapor_dep.module("vapor");

    const config_module = vapor_module.import_table.get("config") orelse blk: {
        const module = b.createModule(.{
            .root_source_file = b.path("src/config.zig"),
            .target = target,
            .optimize = optimize,
        });
        vapor_module.addImport("config", module);
        break :blk module;
    };

    // Theme — styling layer (depends on vapor)
    const theme_module = vapor_module.import_table.get("theme") orelse blk: {
        const module = b.createModule(.{
            .root_source_file = b.path("src/Theme.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "vapor", .module = vapor_module },
            },
        });
        vapor_module.addImport("theme", module);
        break :blk module;
    };

    // Vaporize — utility layer (depends on vapor)
    const vaporize_dep = b.dependency("vaporize", .{
        .target = target,
        .optimize = optimize,
    });
    const vaporize_module = vaporize_dep.module("vaporize");
    vaporize_module.addImport("vapor", vapor_module);

    // Opaque UI — component library (depends on vapor, theme, config)
    const opaque_ui_dep = b.dependency("opaque_ui", .{
        .target = target,
        .optimize = optimize,
    });
    const opaque_ui_module = opaque_ui_dep.module("opaque_ui");
    opaque_ui_module.addImport("vapor", vapor_module);
    opaque_ui_module.addImport("theme", theme_module);
    opaque_ui_module.addImport("config", config_module);

    const imports = b.allocator.dupe(std.Build.Module.Import, &.{
        .{ .name = "vapor", .module = vapor_module },
        .{ .name = "theme", .module = theme_module },
        .{ .name = "config", .module = config_module },
        .{ .name = "vaporize", .module = vaporize_module },
        .{ .name = "opaque-ui", .module = opaque_ui_module },
        .{ .name = "build_options", .module = build_options_module },
        .{ .name = "keystone", .module = vapor_dep.module("keystone") },
    }) catch @panic("OOM");

    const exe = b.addExecutable(.{
        .name = "vapor",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = imports,
        }),
    });
    // No main: the runtime calls the exports.
    exe.entry = .disabled;
    exe.rdynamic = true;
    return .{ .exe = exe, .vapor_dep = vapor_dep, .imports = imports };
}

pub fn build(b: *std.Build) void {
    // ---------------------
    //  Build options
    // ---------------------
    const generate = b.option(bool, "generate", "Generate HTML") orelse false;
    const static = b.option(bool, "static", "Statically link the wasm module") orelse false;
    const atomic = b.option(bool, "atomic", "Atomically link the wasm module") orelse false;
    const backend_base_url = b.option([]const u8, "backend_base_url", "Backend base URL for client fetches (e.g. http://localhost:8080, https://api.example.com, or empty for same-origin)") orelse "http://localhost:8080";
    const google_client_id = b.option([]const u8, "google_client_id", "Google OAuth client id for sign-in; the backend's GOOGLE_CLIENT_ID must be the same client") orelse "403015953227-ed9i03idht6bvapcp8esnf0bgen24nl6.apps.googleusercontent.com";
    const optimize = b.standardOptimizeOption(.{});

    const ryven_version = b.option([]const u8, "version", "The ryven binary's version, such as 0.7.0 (default: dev); the release sets it from its tag") orelse "dev";

    // ---------------------
    //  Mac app
    // ---------------------
    // `zig build macos` builds this same app as a Mac program, and
    // `metal vapor run --mac` runs it in a window.
    if (@hasDecl(vapor_build, "addMacApp")) {
        const mac_id = "run.kyber.ryven";
        const mac_origin = "http://localhost:5173";
        // The server inside Ryven.app (src/mac/Server.zig): the API alone.
        // Once ryven's vapor has helpers (after 4.1.0), this needs no asking.
        const has_helpers = @hasField(vapor_build.MacBundle, "helpers");
        var mac_bundle: vapor_build.MacBundle = .{
            .id = mac_id,
            .version = if (std.mem.eql(u8, ryven_version, "dev")) "0.0.0" else ryven_version,
            .icon = b.path("macos/icon.png"),
        };
        if (has_helpers and optimize != .debug) {
            if (b.lazyDependency("ryven_backend", .{
                .target = b.graph.host,
                .optimize = .safe,
                .version = ryven_version,
            })) |backend| mac_bundle.helpers = b.allocator.dupe(vapor_build.MacHelper, &.{
                .{ .name = "ryven-server", .program = backend.artifact("ryven-backend").getEmittedBin() },
            }) catch @panic("OOM");
        }
        const mac_options = b.addOptions();
        mac_options.addOption([]const u8, "mac_id", mac_id);
        mac_options.addOption([]const u8, "mac_origin", mac_origin);
        mac_options.addOption([]const u8, "backend_base_url", backend_base_url);
        mac_options.addOption([]const u8, "google_client_id", google_client_id);
        const mac_options_module = mac_options.createModule();
        // src/mac/Keychain.zig
        mac_options_module.linkFramework("Security", .{});
        mac_options_module.linkFramework("CoreFoundation", .{});
        _ = vapor_build.addMacApp(b, .{
            .name = "ryven",
            .title = "Ryven",
            .width = 1280,
            .height = 820,
            .root_source_file = b.path("src/main.zig"),
            .config = b.path("src/config.zig"),
            .theme = b.path("src/Theme.zig"),
            .optimize = optimize,
            // `metal vapor release --mac` makes zig-out/macos/Ryven.app of these.
            .bundle = mac_bundle,
            // The site takes these from Google Fonts. They are not in assets/, which
            // `zig build ryven` puts into the site.
            .fonts = &.{
                b.path("assets/fonts/bootstrap-icons.woff2"),
                b.path("macos/fonts/Barlow-Thin.ttf"),
                b.path("macos/fonts/Barlow-ExtraLight.ttf"),
                b.path("macos/fonts/Barlow-Light.ttf"),
                b.path("macos/fonts/Barlow-Regular.ttf"),
                b.path("macos/fonts/Barlow-Medium.ttf"),
                b.path("macos/fonts/Barlow-SemiBold.ttf"),
                b.path("macos/fonts/Barlow-Bold.ttf"),
                b.path("macos/fonts/BrunoAce-Regular.ttf"),
                b.path("macos/fonts/IBMPlexSans.ttf"),
                b.path("macos/fonts/Montserrat.ttf"),
            },
            // The body's in template.html.
            .font_family = "Barlow, sans-serif",
            .icon_css = b.path("assets/css/bootstrap-icons.css"),
            .files = &.{"assets/ryven_logo.svg"},
            .base_url = mac_origin,
            .imports = &.{
                .{ .name = "vaporize", .from = .{ .package = "vaporize" } },
                .{ .name = "opaque-ui", .from = .{ .package = "opaque_ui" } },
                .{ .name = "keystone", .from = .{ .package = "vapor" } },
                .{ .name = "build_options", .from = .{ .module = mac_options_module } },
            },
        });
    } else {
        const too_old = b.addFail("this version of vapor cannot build Mac apps; a newer one is needed");
        b.step("macos", "Build the app as a Mac program").dependOn(&too_old.step);
    }

    const wasm_target = b.standardTargetOptions(.{
        .default_target = .{ .cpu_arch = .wasm32, .os_tag = .wasi },
    });

    const app = addApp(b, .{
        .target = wasm_target,
        .optimize = optimize,
        .static = static,
        .atomic = atomic,
        .backend_base_url = backend_base_url,
        .google_client_id = google_client_id,
    });
    // `-Ddev`, for quick builds while developing; `metal vapor run` uses it.
    vapor_build.addDevOption(b, app.exe);
    b.installArtifact(app.exe);

    // vapor's JS runtime, served beside the wasm.
    b.getInstallStep().dependOn(&b.addInstallBinFile(app.vapor_dep.namedLazyPath("runtime"), "bundle.min.js").step);
    b.getInstallStep().dependOn(&b.addInstallBinFile(app.vapor_dep.namedLazyPath("runtime-browser"), "browser.min.js").step);

    // ---------------------
    //  Check: compiles every route, used or not (src/check.zig)
    // ---------------------
    const check_obj = b.addObject(.{
        .name = "ryven-check",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/check.zig"),
            .target = wasm_target,
            .optimize = optimize,
            .imports = app.imports,
        }),
    });
    const check_step = b.step("check", "Type-check every route, including ones no page uses yet");
    check_step.dependOn(&check_obj.step);

    // ---------------------
    //  ryven: the dashboard and its backend in one binary
    // ---------------------
    // The app as it ships, fetching from the origin that served it, and
    // the backend with that app built in (backend/tools/embed_site.zig).
    // The backend builds for this machine, or for `-Dryven-target`.
    const ryven_step = b.step("ryven", "Build zig-out/bin/ryven: the dashboard and its API in one binary");
    const ryven_target = b.option([]const u8, "ryven-target", "The target to build the ryven binary for, such as x86_64-linux-gnu (default: this machine)");
    const ryven_optimize = b.option(std.lang.Optimize, "ryven-optimize", "How to build the ryven binary's server (default: ReleaseSafe)") orelse .safe;
    const shipped = addApp(b, .{
        .target = wasm_target,
        .optimize = .small,
        .static = false,
        .atomic = false,
        .backend_base_url = "",
        .google_client_id = google_client_id,
    });
    const site = b.addWriteFiles();
    _ = site.addCopyFile(shipped.exe.getEmittedBin(), "zig-out/bin/vapor.wasm");
    _ = site.addCopyFile(shipped.vapor_dep.namedLazyPath("runtime"), "bundle.min.js");
    _ = site.addCopyFile(shipped.vapor_dep.namedLazyPath("runtime-browser"), "browser.min.js");
    _ = site.addCopyFile(b.path("template.html"), "template.html");
    _ = site.addCopyDirectory(b.path("assets"), "assets", .{});
    const server_target = if (ryven_target) |triple|
        b.resolveTargetQuery(std.Target.Query.parse(.{ .arch_os_abi = triple }) catch @panic("-Dryven-target: not a target triple"))
    else
        b.graph.host;
    if (b.lazyDependency("ryven_backend", .{
        .target = server_target,
        .optimize = ryven_optimize,
        .site = site.getDirectory(),
        .version = ryven_version,
    })) |backend| {
        ryven_step.dependOn(&b.addInstallArtifact(backend.artifact("ryven"), .{}).step);
    }

    // ---------------------
    //  Run step
    // ---------------------
    const run_cmd = b.addRunArtifact(app.exe);
    run_cmd.step.dependOn(b.getInstallStep());

    run_cmd.addPassthruArgs();

    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);

    // Optional: wire up the HTML generator before compilation
    if (generate) {
        const build_options = b.addOptions();
        build_options.addOption([]const u8, "backend_base_url", backend_base_url);
        build_options.addOption([]const u8, "google_client_id", google_client_id);
        const gen_step = generateHtml(b, static, atomic, build_options.createModule());
        app.exe.step.dependOn(gen_step);
    }
}
