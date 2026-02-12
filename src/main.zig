const std = @import("std");
const Vapor = @import("vapor");
const Center = Vapor.Center;
const Button = Vapor.Button;
const Text = Vapor.Text;
const TextFmt = Vapor.TextFmt;
const TextField = Vapor.TextField;
const Heading = Vapor.Heading;
const Acorn = @import("routes/acorn/Dashboard.zig");
const Opaque = @import("components/Opaque.zig");
const Overlay = @import("components/OverlayManager.zig");
const Database = @import("routes/acorn/Database.zig");
const Theme = @import("theme");
const SqlEditorPage = @import("routes/acorn/Sqleditorpage.zig");
const Box = Vapor.Box;
const Stack = Vapor.Stack;
const Toast = Opaque.Toast;
const Overview = @import("routes/acorn/Overview.zig");
const Router = @import("routes/ryven/Router.zig");
const ErrorDashboard = @import("routes/error/Errordashboard.zig");

fn layout(page: *const fn () void) void {
    Box()
        .width(.percent(100))
        .height(.percent(100))
        .scroll(.none())
        .layout(.top_left)
        .children({
        Acorn.renderNavigation();
        Stack()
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

const S = struct { name: []const u8 };

fn sample(name: S, _: *Vapor.Event) void {
    // std.log.info("sample {s}", .{name.name});
    std.log.info("sample {s}", .{name.name});
}

fn Test() void {
    Vapor.Box().onEventCtx(.click, sample, .{S{ .name = "test" }}).items(.{
        Text("Test").font(16, 300, .black),
        Vapor.Box().background(.red).items(.{
            Text("Inside Box").font(16, 300, .black),
        }),
        Vapor.List().children({
            const item_1 = "Item 1";
            const item_2 = "Item 2";
            Text(item_1).font(16, 300, .green).end();
            Text(item_2).font(16, 300, .blue).end();
            Vapor.Stack().items(.{
                Vapor.Icon(.lock).font(16, 300, .black),
                Vapor.Icon(.unlock).font(16, 300, .black),
            });
        }),
    });
}

// Initialize Vapor
export fn init() void {
    Vapor.init(.{ .mode = .atomic });
    Opaque.initAnimations();
    Opaque.init();
    Opaque.new();
    Overlay.init();
    // Vapor.Page(.{ .route = "/" }, Counter, null);
    Vapor.lib.registerLayout("/", layout, .{}) catch unreachable;
    // Router.init();
    ErrorDashboard.init();
    // Overview.init();
    // Acorn.init();
    // Database.init();
    // SqlEditorPage.init();

    // Vapor.Page(.{ .route = "/" }, Test, null);

    // Global style variables
    Vapor.setGlobalStyleVariables(.{ // Adds 11kb
        .themes = &.{
            Vapor.ThemeDefinition{ .name = "light", .theme = Theme.Light, .default = true },
            Vapor.ThemeDefinition{ .name = "dark", .theme = Theme.Dark },
        },
    });
}

pub const std_options = std.Options{
    .log_level = .debug,
    .logFn = Vapor.lib.log,
};

pub fn main() void {}
