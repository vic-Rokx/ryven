const std = @import("std");
const Vapor = @import("vapor");
const Center = Vapor.Center;
const Button = Vapor.Button;
const Text = Vapor.Text;
const TextFmt = Vapor.TextFmt;
const TextField = Vapor.TextField;
const Heading = Vapor.Heading;
const Shell = @import("routes/acorn/Shell.zig");
const Opaque = @import("opaque-ui");
const KeyStone = @import("keystone");
const backend = @import("routes/backend.zig");
const Database = @import("routes/acorn/Database.zig");
const Theme = @import("theme");
const SqlEditorPage = @import("routes/acorn/Sqleditorpage.zig");
const Row = Vapor.Row;
const Stack = Vapor.Stack;
const Toast = Opaque.Toast;
const Overview = @import("routes/acorn/Overview.zig");
const Advisors = @import("routes/acorn/Advisors.zig");
const Queries = @import("routes/acorn/Queries.zig");
const Sessions = @import("routes/acorn/Sessions.zig");
const Roles = @import("routes/acorn/Roles.zig");
const Wal = @import("routes/acorn/Wal.zig");
const Extensions = @import("routes/acorn/Extensions.zig");
const Router = @import("routes/router/Router.zig");
const ErrorDashboard = @import("routes/error/ErrorDashboard.zig");
const LoginPage = @import("routes/auth/login/Page.zig");
const CallbackPage = @import("routes/auth/callback/Page.zig");

fn layout(page: *const fn () void) void {
    Row()
        .width(.percent(100))
        .height(.percent(100))
        .scroll(.none())
        .layout(.top_left)
        .children({
        Shell.renderNavigation();
        Stack()
            .pl(60)
            .responsive(.mobile, .{ .padding = .all(0) })
            .width(.grow)
            .height(.percent(100))
            .children({
            // Header
            Shell.renderHeader();
            Vapor.Spacer(32)
                .width(.percent(100))
                .end();

            // Content
            Stack()
                .width(.percent(100))
                .height(.grow)
                .scroll(.scrollY())
                .children({
                page();
            });
        });
    });
    Toast.renderStackAt(.top_right);
}

fn loginLayout(page: *const fn () void) void {
    Row()
        .width(.percent(100))
        .height(.percent(100))
        .scroll(.none())
        .layout(.top_left)
        .children({
        page();
    });
}

// Initialize Vapor
pub export fn init() void {
    Vapor.init(.{ .mode = .atomic });

    Vapor.Animation.new();
    Opaque.new();
    Opaque.initAnimations();
    Opaque.OverlayManager.init();

    Vapor.Animation.init("square-dash")
        .at(0).set(.strokeDashoffset, 0)
        .at(100).set(.strokeDashoffset, -184)
        .duration(1000)
        .easing(.linear)
        .infinite()
        .build();

    LoginPage.init();
    CallbackPage.init();
    ErrorDashboard.init();
    Overview.init();
    Advisors.init();
    Queries.init();
    Sessions.init();
    Roles.init();
    Wal.init();
    Extensions.init();
    Router.init();
    SqlEditorPage.init();
    Database.init(); // Must be after SqlEditorPage.init()

    Vapor.lib.registerLayout("/", layout, .{}) catch unreachable;
    Vapor.lib.registerLayout("/auth", loginLayout, .{ .reset = true }) catch unreachable;
    if (backend.MacServer != void) {
        backend.MacServer.init();
        @import("mac/ConnectPage.zig").init();
        Vapor.lib.registerLayout("/connect", loginLayout, .{ .reset = true }) catch unreachable;
    }
    // Global style variables
    Vapor.setGlobalStyleVariables(.{ // Adds 11kb
        .themes = &.{
            Vapor.ThemeDefinition{ .name = "light", .theme = Theme.Light, .default = true },
            Vapor.ThemeDefinition{ .name = "dark", .theme = Theme.Dark },
        },
    });
    KeyStone.init(.{
        .clients = .{
            .google = .{ .client_id = backend.google_client_id },
        },
        .hook_path = "/auth/callback",
        .backend_url = backend.baseUrl(),
    });
}

pub const std_options = std.Options{
    .log_level = .debug,
    .logFn = Vapor.lib.log,
};

extern fn recordPanic(ptr: [*]const u8, len: usize) void;
