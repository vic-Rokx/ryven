const std = @import("std");
const Vapor = @import("vapor");
const Opaque = @import("opaque-ui");
const backend = @import("../backend.zig");

const Stack = Vapor.Stack;
const Row = Vapor.Row;
const Spacer = Vapor.Spacer;
const Text = Vapor.Text;
const Box = Vapor.Box;
const Icon = Vapor.Icon;
const Field = Opaque.Field;
const Button = Opaque.Button;
const KeyStone = Vapor.KeyStone;

const fetch = Vapor.Kit.Fetch.fetch;

pub const Settings = struct {
    full_name: []const u8 = "",
    email: []const u8 = "",
    workspace: []const u8 = "",
    marketing_emails: bool = true,
    product_updates: bool = true,
    security_alerts: bool = true,
};

var settings: Settings = .{
    .full_name = "Jane Doe",
    .email = "jane@ryven.app",
    .workspace = "Main workspace",
    .marketing_emails = false,
    .product_updates = true,
    .security_alerts = true,
};

var save_message: []const u8 = "";
var save_error: bool = false;
var is_saving: bool = false;

pub fn init() void {
    Vapor.Page(.{ .route = "/settings" }, render, null);
}

fn onToggleMarketing() void {
    settings.marketing_emails = !settings.marketing_emails;
}

fn onToggleProductUpdates() void {
    settings.product_updates = !settings.product_updates;
}

fn onToggleSecurityAlerts() void {
    settings.security_alerts = !settings.security_alerts;
}

fn saveSettings() void {
    if (is_saving) return;

    save_message = "Saving settings...";
    save_error = false;
    is_saving = true;

    const payload = Vapor.utils.stringify(settings, .frame) catch unreachable;
    fetch(backend.url("/users/profile/settings"), .{
        .method = .POST,
        .use_credentials = true,
        .body_type = .json,
        .body = payload,
    }).handle(onSaveComplete);
}

fn onSaveComplete(response: Vapor.Kit.Response) void {
    is_saving = false;

    switch (response) {
        .Ok => {
            save_error = false;
            save_message = "Settings updated.";
        },
        .Err => |err| {
            _ = err;
            save_error = true;
            save_message = "Could not save settings right now.";
        },
    }
}

fn logout() void {
    KeyStone.signOut();
    Vapor.Kit.navigate("/auth/login");
}

fn goToProfiles() void {
    Vapor.Kit.navigate("/profiles");
}

fn fieldComponent(field: *Field) Vapor.Builder(.pure) {
    return Stack()
        .width(.percent(100))
        .height(.px(38))
        .border(.sharp(.all(1), if (field.is_focused) .palette(.tint) else .palette(.border_color_light)))
        .background(field.background);
}

fn sectionTitle(label: []const u8, subtitle: []const u8) void {
    Stack()
        .width(.percent(100))
        .spacing(4)
        .children({
        Text(label)
            .font(18, 300, .palette(.text_color))
            .fontFamily("IBM Plex Sans,monospace")
            .end();
        Text(subtitle)
            .font(13, 100, .palette(.text_color))
            .opacity(0.7)
            .fontFamily("IBM Plex Sans,monospace")
            .end();
    });
}

var user: ?KeyStone.AuthUser = null;
fn mount() void {
    user = KeyStone.getUser();
}

pub fn render() void {
    Stack()
        .width(.percent(100))
        .height(.percent(100))
        .padding(.all(16))
        .spacing(16)
        .onMount(mount, .{})
        .children({
        if (user) |*u| {
            Row()
                .width(.percent(100))
                .layout(.left_center)
                .children({
                Stack()
                    .spacing(4)
                    .children({
                    Text("Settings")
                        .font(26, 300, .palette(.text_color))
                        .fontFamily("IBM Plex Sans,monospace")
                        .end();
                    Text("Update your account, preferences, and session controls.")
                        .font(13, 100, .palette(.text_color))
                        .opacity(0.75)
                        .fontFamily("IBM Plex Sans,monospace")
                        .end();
                });
                Spacer(0)
                    .width(.grow)
                    .end();

                Box()
                    .spacing(10)
                    .children({
                    Button(logout, .{})
                        .background(.transparentize(.palette(.tint), 1))
                        .height(.px(36))
                        .padding(.xy(12, 6))
                        .pointer()
                        .children({
                        Text("Log out")
                            .font(14, 300, .palette(.background))
                            .end();
                    });
                });
            });

            Box()
                .width(.percent(100))
                .height(.px(1))
                .background(.palette(.border_color_light))
                .end();

            Stack()
                .width(.percent(100))
                .spacing(12)
                .children({
                sectionTitle("Profile", "Basic information shown in your account.");
                Field.create(.{ .label = "Full name", .value = .{ .string = &u.name } })
                    .Component(fieldComponent);
                Field.create(.{ .label = "Email", .type = .email, .value = .{ .email = &u.email } })
                    .Component(fieldComponent);
                Field.create(.{ .label = "Workspace", .value = .{ .string = &settings.workspace } })
                    .Component(fieldComponent);
            });

            Stack()
                .width(.percent(100))
                .spacing(10)
                .children({
                sectionTitle("Notifications", "Choose what updates you receive.");

                Row()
                    .width(.percent(100))
                    .layout(.left_center)
                    .children({
                    Text("Product updates")
                        .font(14, 100, .palette(.text_color))
                        .fontFamily("IBM Plex Sans,monospace")
                        .end();
                    Spacer(0)
                        .width(.grow)
                        .end();
                    Opaque.Switch.render("product_updates", onToggleProductUpdates, .{});
                });

                Row()
                    .width(.percent(100))
                    .layout(.left_center)
                    .children({
                    Text("Security alerts")
                        .font(14, 100, .palette(.text_color))
                        .fontFamily("IBM Plex Sans,monospace")
                        .end();
                    Spacer(0)
                        .width(.grow)
                        .end();
                    Opaque.Switch.render("security_alerts", onToggleSecurityAlerts, .{});
                    // Button(onToggleSecurityAlerts, .{})
                    //     .padding(.xy(8, 4))
                    //     .border(.simple(.palette(.border_color_light)))
                    //     .textColor(if (settings.security_alerts) .palette(.tint) else .palette(.text_color))
                    //     .children({
                    //     Icon(if (settings.security_alerts) .check2 else .x_lg)
                    //         .fontSize(14)
                    //         .end();
                    //     Text(if (settings.security_alerts) "On" else "Off")
                    //         .fontFamily("IBM Plex Sans,monospace")
                    //         .fontSize(12)
                    //         .end();
                    // });
                });

                Row()
                    .width(.percent(100))
                    .layout(.left_center)
                    .children({
                    Text("Marketing emails")
                        .font(14, 100, .palette(.text_color))
                        .fontFamily("IBM Plex Sans,monospace")
                        .end();
                    Spacer(0)
                        .width(.grow)
                        .end();
                    Opaque.SwitchComponent(onToggleMarketing, .{})
                        .default(settings.marketing_emails)
                        .render();
                    // Button(onToggleMarketing, .{})
                    //     .padding(.xy(8, 4))
                    //     .border(.simple(.palette(.border_color_light)))
                    //     .textColor(if (settings.marketing_emails) .palette(.tint) else .palette(.text_color))
                    //     .children({
                    //     Icon(if (settings.marketing_emails) .check2 else .x_lg)
                    //         .fontSize(14)
                    //         .end();
                    //     Text(if (settings.marketing_emails) "On" else "Off")
                    //         .fontFamily("IBM Plex Sans,monospace")
                    //         .fontSize(12)
                    //         .end();
                    // });
                });
            });

            Row()
                .width(.percent(100))
                .layout(.left_center)
                .children({
                if (save_message.len > 0) {
                    Text(save_message)
                        .font(13, 100, if (save_error) .hex("#ef4444") else .hex("#10b981"))
                        .fontFamily("IBM Plex Sans,monospace")
                        .end();
                } else {
                    Text(" ")
                        .font(13, 100, .transparent)
                        .end();
                }
                Spacer(0)
                    .width(.grow)
                    .end();

                Button(saveSettings, .{})
                    .background(.transparentize(.palette(.tint), 1))
                    .height(.px(36))
                    .padding(.xy(12, 6))
                    .textColor(.palette(.background))
                    .pointer()
                    .children({
                    Icon(.check2)
                        .fontSize(12)
                        .end();
                    Text(if (is_saving) "Saving..." else "Save settings")
                        .font(14, 300, .palette(.background))
                        .end();
                });
            });
        }
    });
}
