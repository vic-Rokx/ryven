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
const TablesPage = @import("routes/tables/Page.zig");
const ProfilesPage = @import("routes/profiles/Page.zig");

fn layout(page: *const fn () void) void {
    Box()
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

const S = struct { name: []const u8 };

fn sample(data: S) void {
    std.log.info("Hi {s}!", .{data.name});
    unreachable;
}

var count: usize = 0;
fn increment(count_ptr: *usize) void {
    count_ptr.* += 1;
}

fn Test() void {
    Vapor.ButtonCtx(sample, .{S{ .name = "Leon" }}).padding(.all(12)).items(.{
        Text("Test").font(16, 300, .black),
    });
    Vapor.ButtonCtx(increment, .{&count}).padding(.all(12)).items(.{
        TextFmt("Increment {d}", .{count}).font(16, 300, .black),
    });
}

// Initialize Vapor
export fn init() void {
    Vapor.init(.{ .mode = .atomic });
    Opaque.initAnimations();

    Vapor.Animation.init("square-dash")
        .at(0).set(.strokeDashoffset, 0)
        .at(100).set(.strokeDashoffset, -184)
        .duration(1000)
        .easing(.linear)
        .infinite()
        .build();

    Opaque.new();
    Overlay.init();
    Vapor.lib.registerLayout("/", layout, .{}) catch unreachable;
    Acorn.init();
    Router.init();
    ErrorDashboard.init();
    Overview.init();
    SqlEditorPage.init();
    Database.init(); // Must be after SqlEditorPage.init()
    TablesPage.init();
    ProfilesPage.init();

    Vapor.Page(.{ .route = "/" }, Test, null);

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

// pub fn panic(msg: []const u8, error_return_trace: ?*std.builtin.StackTrace, ret_addr: ?usize) noreturn {
//     std.log.err("panic: {s} {any} {any}", .{ msg, error_return_trace, ret_addr });
//     // Call out to JS to record state before dying
//     // recordPanic(msg.ptr, msg.len);
//
//     // Still need to be noreturn
//     while (true) {
//         @breakpoint();
//     }
// }

extern fn recordPanic(ptr: [*]const u8, len: usize) void;

pub fn main() void {}
