const std = @import("std");
const Vapor = @import("vapor");
const Center = Vapor.Center;
const Button = Vapor.Button;
const Text = Vapor.Text;
const TextFmt = Vapor.TextFmt;
const TextField = Vapor.TextField;
const Heading = Vapor.Heading;
const Acorn = @import("routes/acorn/Dashboard.zig");
const Opaque = @import("opaque-ui");
const KeyStone = Vapor.KeyStone;
const backend = @import("routes/backend.zig");
const Database = @import("routes/acorn/Database.zig");
const Theme = @import("theme");
const SqlEditorPage = @import("routes/acorn/Sqleditorpage.zig");
const Row = Vapor.Row;
const Stack = Vapor.Stack;
const Toast = Opaque.Toast;
const Overview = @import("routes/acorn/Overview.zig");
const Router = @import("routes/ryven/Router.zig");
const ErrorDashboard = @import("routes/error/Errordashboard.zig");
const TablesPage = @import("routes/tables/Page.zig");
const ProfilesPage = @import("routes/profiles/Page.zig");
const SettingsPage = @import("routes/settings/Page.zig");
const Fetch = Vapor.Fetch.Fetch;
const LoginPage = @import("routes/auth/login/Page.zig");
const CallbackPage = @import("routes/auth/callback/Page.zig");

fn layout(page: *const fn () void) void {
    Row()
        .width(.percent(100))
        .height(.percent(100))
        .scroll(.none())
        .layout(.top_left)
        .children({
        Acorn.renderNavigation();
        Stack()
            .pl(60)
            .width(.grow)
            .height(.percent(100))
            .children({
            // Header
            Acorn.renderHeader();
            Vapor.Spacer(32)
                .width(.percent(100))
                .end();

            // Content
            Stack()
                .width(.percent(100))
                .height(.grow)
                .scroll(.scroll_y())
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

    Fetch.init();
    Vapor.Fetch.Fetch.init(); // We need to handle this better when we forget to call init()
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

    Acorn.init();
    // LoginPage.init();
    // CallbackPage.init();
    Router.init();
    // ErrorDashboard.init();
    // Overview.init();
    // SettingsPage.init();
    // SqlEditorPage.init();
    // Database.init(); // Must be after SqlEditorPage.init()
    // TablesPage.init();
    // ProfilesPage.init();

    Vapor.lib.registerLayout("/", layout, .{}) catch unreachable;
    Vapor.lib.registerLayout("/auth", loginLayout, .{ .reset = true }) catch unreachable;
    // Global style variables
    Vapor.setGlobalStyleVariables(.{ // Adds 11kb
        .themes = &.{
            Vapor.ThemeDefinition{ .name = "light", .theme = Theme.Light, .default = true },
            Vapor.ThemeDefinition{ .name = "dark", .theme = Theme.Dark },
        },
    });
    KeyStone.init(.{
        .clients = .{
            .google = .{ .client_id = "403015953227-ed9i03idht6bvapcp8esnf0bgen24nl6.apps.googleusercontent.com" },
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
