//! The app's shell: the navigation rail down the left, expanded on hover
//! and behind a menu button on phones, and the header above each page.
//! `Theme` is the palette the pages share.
const std = @import("std");
const Vapor = @import("vapor");
const Text = Vapor.Text;
const Row = Vapor.Row;
const Stack = Vapor.Stack;
const Icon = Vapor.Icon;
const Button = Vapor.Button;
const toggleTheme = @import("theme").toggleTheme;
const Router = @import("../ryven/Router.zig");
const font_family: []const u8 = "Barlow";

const NavItem = enum {
    overview,
    errors,
    database,
    router,
    sql_editor,
    profiles,
    tables,
    settings,

    pub fn label(self: NavItem) []const u8 {
        return switch (self) {
            .overview => "Overview",
            .errors => "Errors",
            .database => "Database",
            .router => "Router",
            .sql_editor => "Sql Editor",
            .profiles => "Profiles",
            .tables => "Tables",
            .settings => "Settings",
        };
    }

    pub fn route(self: NavItem) []const u8 {
        return switch (self) {
            .overview => "/",
            .errors => "/errors",
            .database => "/database",
            .router => "/router",
            .sql_editor => "/sql_editor",
            .profiles => "/profiles",
            .tables => "/tables",
            .settings => "/settings",
        };
    }

    pub fn icon(self: NavItem) Vapor.IconTokens {
        return switch (self) {
            .overview => .camera2,
            .errors => .bar_chart_line,
            .database => .database,
            .router => .router,
            .sql_editor => .braces,
            .profiles => .lock,
            .tables => .table,
            .settings => .gear,
        };
    }
};

var selected_nav: NavItem = .overview;

/// The rail is wide while the mouse is over it.
var hover_expanded: bool = false;

pub const Theme = struct {
    pub const row_background = Vapor.Types.Color.hex("#FBFBF9");
    // pub const bg_base = Vapor.Types.Color.hex("#f8f7f3");
    pub const bg_base = Vapor.Types.Color.palette(.background);
    pub const bg_card = Vapor.Types.Color.palette(.background);
    pub const bg_elevated = Vapor.Types.Color.palette(.background);
    pub const bg_hover = Vapor.Types.Color.hex("#3f3f46");
    pub const border = Vapor.Types.Color.hex("#27272a");
    pub const border_light = Vapor.Types.Color.hex("#3f3f46");
    pub const text = Vapor.Types.Color.palette(.text_color);
    pub const text_secondary = Vapor.Types.Color.hex("#a1a1aa");
    pub const text_muted = Vapor.Types.Color.hex("#71717a");
    pub const accent = Vapor.Types.Color.hex("#6366f1");
    pub const accent_hover = Vapor.Types.Color.hex("#818cf8");
    pub const success = Vapor.Types.Color.hex("#10b981");
    pub const warning = Vapor.Types.Color.hex("#F5590B");
    pub const err = Vapor.Types.Color.hex("#ef4444");
    pub const gradient_start = Vapor.Types.Color.hex("#6366f1");
    pub const gradient_end = Vapor.Types.Color.hex("#8b5cf6");
};

fn selectNav(item: NavItem) void {
    phone_menu_open = false;
    Vapor.navigate(item.route());
    Vapor.lib.store("selected_nav", @tagName(item));
    selected_nav = item;
    is_hovered = true;
}

const ICON_AREA_WIDTH = 40; // Fixed width for icon column
const SIDEBAR_COLLAPSED = 40 + 10 + 10; // icon + padding both sides = 80px
const SIDEBAR_EXPANDED = 240; // or whatever you want

fn SmallMenu() void {
    // Logo
    Row()
        .width(.percent(100))
        .layout(.left_center)
        .spacing(12)
        .children({
        Row()
            .height(.px(40))
            .width(.px(ICON_AREA_WIDTH))
            .layout(.center)
            .children({
            // Icon(.flower)
            //     .font(20, 700, .black)
            //     .end();
            Vapor.Graphic(.{ .src = "/assets/ryven_logo.svg" })
                .fill(.palette(.text_color))
                .layout(.center)
                .size(.full)
                .end();
        });
    });

    // Navigation Items
    Stack()
        .height(.expand)
        .width(.percent(100))
        .layout(.top_left)
        .children({
        for (std.enums.values(NavItem)) |nav_item| {
            if (nav_item == .settings) continue;
            const is_active = selected_nav == nav_item;
            Vapor.Button(selectNav, .{nav_item})
                .ariaLabel(nav_item.label())
                .attribute("aria-current", if (is_active) "page" else "false")
                .layout(.left_center)
                .width(.px(40))
                .height(.px(40))
                .pointer()
                .duration(150)
                .background(if (is_active) .transparentize(.palette(.tint), 1) else .transparent)
                .pos(.relative)
                .children({
                Row()
                    .height(.px(40))
                    .width(.px(40))
                    .layout(.center)
                    .children({
                    Icon(nav_item.icon())
                        .font(14, 100, if (nav_item == selected_nav) .palette(.background) else Theme.text_secondary)
                        .end();
                });
                if (is_active) {
                    const border_tl: Vapor.Types.Border = if (!is_hovered) .sharp(.{ .bottom = 1, .right = 1 }, .palette(.tint)) else .sharp(.{ .top = 1, .left = 1 }, .darken(.palette(.tint), 0.5));
                    const border_tl_pos: Vapor.Types.Position = if (!is_hovered) .tl(.px(-6), .px(-6), .absolute) else .tl(.px(-1), .px(-1), .absolute);
                    Row()
                        .pos(border_tl_pos)
                        .width(.px(6))
                        .height(.px(6))
                        .border(border_tl)
                        .children({});

                    const border_tr: Vapor.Types.Border = if (!is_hovered) .sharp(.{ .bottom = 1, .left = 1 }, .palette(.tint)) else .sharp(.{ .top = 1, .right = 1 }, .darken(.palette(.tint), 0.5));
                    const border_tr_pos: Vapor.Types.Position = if (!is_hovered) .tr(.px(-6), .px(-6), .absolute) else .tr(.px(-1), .px(-1), .absolute);

                    Row()
                        .pos(border_tr_pos)
                        .width(.px(6))
                        .height(.px(6))
                        .border(border_tr)
                        .children({});

                    const border_bl: Vapor.Types.Border = if (!is_hovered) .sharp(.{ .top = 1, .right = 1 }, .palette(.tint)) else .sharp(.{ .bottom = 1, .left = 1 }, .darken(.palette(.tint), 0.5));
                    const border_bl_pos: Vapor.Types.Position = if (!is_hovered) .bl(.px(-6), .px(-6), .absolute) else .bl(.px(-1), .px(-1), .absolute);

                    Row()
                        .pos(border_bl_pos)
                        .width(.px(6))
                        .height(.px(6))
                        .border(border_bl)
                        .children({});

                    const border_br: Vapor.Types.Border = if (!is_hovered) .sharp(.{ .top = 1, .left = 1 }, .palette(.tint)) else .sharp(.{ .bottom = 1, .right = 1 }, .darken(.palette(.tint), 0.5));
                    const border_br_pos: Vapor.Types.Position = if (!is_hovered) .br(.px(-6), .px(-6), .absolute) else .br(.px(-1), .px(-1), .absolute);

                    Row()
                        .pos(border_br_pos)
                        .width(.px(6))
                        .height(.px(6))
                        .border(border_br)
                        .children({});
                } else {
                    Vapor.Null();
                }
            });
        }
    });
    const is_active = selected_nav == .settings;
    const nav_item = NavItem.settings;
    Vapor.Button(openSettings, .{})
        .ariaLabel(nav_item.label())
        .attribute("aria-current", if (is_active) "page" else "false")
        .layout(.left_center)
        .width(.px(40))
        .height(.px(40))
        .pointer()
        .duration(150)
        .background(if (is_active) .transparentize(.palette(.tint), 1) else .transparent)
        .pos(.relative)
        .children({
        Row()
            .height(.px(40))
            .width(.px(40))
            .layout(.center)
            .children({
            Icon(nav_item.icon())
                .font(14, 100, if (nav_item == selected_nav) .palette(.background) else Theme.text_secondary)
                .end();
        });
        if (is_active) {
            const border_tl: Vapor.Types.Border = if (!is_hovered) .sharp(.{ .bottom = 1, .right = 1 }, .palette(.tint)) else .sharp(.{ .top = 1, .left = 1 }, .darken(.palette(.tint), 0.5));
            const border_tl_pos: Vapor.Types.Position = if (!is_hovered) .tl(.px(-6), .px(-6), .absolute) else .tl(.px(-1), .px(-1), .absolute);
            Row()
                .pos(border_tl_pos)
                .width(.px(6))
                .height(.px(6))
                .border(border_tl)
                .children({});

            const border_tr: Vapor.Types.Border = if (!is_hovered) .sharp(.{ .bottom = 1, .left = 1 }, .palette(.tint)) else .sharp(.{ .top = 1, .right = 1 }, .darken(.palette(.tint), 0.5));
            const border_tr_pos: Vapor.Types.Position = if (!is_hovered) .tr(.px(-6), .px(-6), .absolute) else .tr(.px(-1), .px(-1), .absolute);

            Row()
                .pos(border_tr_pos)
                .width(.px(6))
                .height(.px(6))
                .border(border_tr)
                .children({});

            const border_bl: Vapor.Types.Border = if (!is_hovered) .sharp(.{ .top = 1, .right = 1 }, .palette(.tint)) else .sharp(.{ .bottom = 1, .left = 1 }, .darken(.palette(.tint), 0.5));
            const border_bl_pos: Vapor.Types.Position = if (!is_hovered) .bl(.px(-6), .px(-6), .absolute) else .bl(.px(-1), .px(-1), .absolute);

            Row()
                .pos(border_bl_pos)
                .width(.px(6))
                .height(.px(6))
                .border(border_bl)
                .children({});

            const border_br: Vapor.Types.Border = if (!is_hovered) .sharp(.{ .top = 1, .left = 1 }, .palette(.tint)) else .sharp(.{ .bottom = 1, .right = 1 }, .darken(.palette(.tint), 0.5));
            const border_br_pos: Vapor.Types.Position = if (!is_hovered) .br(.px(-6), .px(-6), .absolute) else .br(.px(-1), .px(-1), .absolute);

            Row()
                .pos(border_br_pos)
                .width(.px(6))
                .height(.px(6))
                .border(border_br)
                .children({});
        } else {
            Vapor.Null();
        }
    });
}

fn hover(_: *Vapor.Event) void {
    hover_expanded = true;
}

fn leave(_: *Vapor.Event) void {
    is_hovered = false;
    hover_expanded = false;
}

var is_hovered: bool = false;

/// On a phone the rail is hidden; the header's menu button opens it,
/// expanded, over the page.
var phone_menu_open: bool = false;

fn togglePhoneMenu() void {
    phone_menu_open = !phone_menu_open;
    // The focus goes into the menu, so Tab walks its items and Escape
    // reaches it.
    if (phone_menu_open) Vapor.onLayout(focusById, .{"nav-rail"});
}

fn closeOnEscape(evt: *Vapor.Event) void {
    if (!phone_menu_open or !std.mem.eql(u8, evt.key(), "Escape")) return;
    phone_menu_open = false;
    Vapor.onLayout(focusById, .{"nav-menu-button"});
}

fn focusById(id: []const u8) void {
    Vapor.lib.focus(id);
}

fn onHoverNav(is_active: bool, _: *Vapor.Event) void {
    if (is_active) {
        is_hovered = true;
    } else {
        is_hovered = false;
    }
}

fn openSettings() void {
    phone_menu_open = false;
    Vapor.navigate(NavItem.settings.route());
    Vapor.lib.store("selected_nav", @tagName(NavItem.settings));
    selected_nav = NavItem.settings;
    is_hovered = true;
}

pub fn renderNavigation() void {
    const path = Vapor.currentPath();
    selected_nav = blk: {
        if (std.mem.eql(u8, path, "/")) {
            break :blk .overview;
        } else if (std.mem.eql(u8, path, "/errors")) {
            break :blk .errors;
        } else if (std.mem.eql(u8, path, "/database")) {
            break :blk .database;
        } else if (std.mem.eql(u8, path, "/router")) {
            break :blk .router;
        } else if (std.mem.eql(u8, path, "/sql_editor")) {
            break :blk .sql_editor;
        } else if (std.mem.eql(u8, path, "/profiles")) {
            break :blk .profiles;
        } else if (std.mem.eql(u8, path, "/tables")) {
            break :blk .tables;
        } else {
            break :blk .settings;
        }
    };

    const expanded = hover_expanded or phone_menu_open;
    const sidebar_width: Vapor.Types.Sizing = if (expanded) .px(SIDEBAR_EXPANDED) else .px(SIDEBAR_COLLAPSED);
    if (phone_menu_open) {
        // Behind the open menu: a tap outside closes it.
        Vapor.Button(togglePhoneMenu, .{})
            .ariaLabel("Close menu")
            .tabIndex(-1)
            .pos(.tl(.px(0), .px(0), .fixed))
            .size(.full)
            .zIndex(99)
            .background(.transparentize(.black, 0.4))
            .end();
    } else {
        Vapor.Null();
    }
    const rail = Row()
        .id("nav-rail")
        // Focused when the phone menu opens; Tab moves on to its items,
        // which show the ring.
        .tabIndex(-1)
        .outline(.none, null)
        .onEvent(.keydown, closeOnEscape, .{})
        .pos(.tl(.percent(0), .percent(0), .fixed))
        .zIndex(100)
        .width(sidebar_width)
        .background(.palette(.background))
        .height(.percent(100))
        .transformOrigin(.left)
        .transition(.{ .properties = &.{ .transform, .width, .opacity, .padding }, .duration = 100, .timing = .easeInOut })
        .border(.right(1, .palette(.border_color_light)))
        .onHover(hover, .{})
        .onLeave(leave, .{});
    const shown = if (phone_menu_open) rail.* else rail.hideOn(.mobile);
    shown.children({
        Stack()
            .pos(.tl(.percent(0), .percent(0), .absolute))
            .width(.percent(100))
            .height(.percent(100))
            .padding(.all(10))
            .spacing(4)
            .children({
            if (!expanded) {
                SmallMenu();
            } else {
                // Logo
                Row()
                    .layout(.left_center)
                    .spacing(12)
                    .children({
                    Row()
                        .height(.px(40))
                        .width(.px(ICON_AREA_WIDTH))
                        .layout(.center)
                        .children({
                        Vapor.Graphic(.{ .src = "/assets/ryven_logo.svg" })
                            .fill(.palette(.text_color))
                            .layout(.center)
                            .size(.squarePx(40))
                            .end();
                    });

                    Stack()
                        .width(.expand)
                        .children({
                        Text("Project")
                            .animationEnter("opaque-fade-in")
                            .animationExit("opaque-fade-out")
                            .font(20, 700, Theme.text)
                            .end();
                    });
                });

                // Navigation Items
                Stack()
                    .width(.percent(100))
                    .height(.expand)
                    .layout(.top_left)
                    .children({
                    for (std.enums.values(NavItem)) |nav_item| {
                        if (nav_item == .settings) continue;
                        const is_active = selected_nav == nav_item;
                        Vapor.Button(selectNav, .{nav_item})
                            .attribute("aria-current", if (is_active) "page" else "false")
                            .pos(.relative)
                            .layout(.left_center)
                            .spacing(12)
                            .width(.percent(100))
                            .height(.px(40))
                            .pointer()
                            .duration(150)
                            .background(if (is_active) .transparentize(.palette(.tint), 1) else .transparent)
                            .hover(.{
                                // .color_mix = if (is_active) .darken(.background_color, .palette(.tint), 0.5) else .darken(.background_color, .palette(.highlight_color), 0),
                                .background = if (is_active) .darken(.palette(.tint), 0.5) else .palette(.highlight_color),
                            })
                            .onHover(onHoverNav, .{is_active})
                            .children({
                            if (is_active) {
                                const border_tl: Vapor.Types.Border = if (!is_hovered) .sharp(.{ .bottom = 1, .right = 1 }, .palette(.tint)) else .sharp(.{ .top = 1, .left = 1 }, .darken(.palette(.tint), 0.5));
                                const border_tl_pos: Vapor.Types.Position = if (!is_hovered) .tl(.px(-6), .px(-6), .absolute) else .tl(.px(-1), .px(-1), .absolute);
                                Row()
                                    .id("nav-button-top-left")
                                    .pos(border_tl_pos)
                                    .width(.px(6))
                                    .height(.px(6))
                                    .border(border_tl)
                                    .children({});

                                const border_tr: Vapor.Types.Border = if (!is_hovered) .sharp(.{ .bottom = 1, .left = 1 }, .palette(.tint)) else .sharp(.{ .top = 1, .right = 1 }, .darken(.palette(.tint), 0.5));
                                const border_tr_pos: Vapor.Types.Position = if (!is_hovered) .tr(.px(-6), .px(-6), .absolute) else .tr(.px(-1), .px(-1), .absolute);

                                Row()
                                    .id("nav-button-top-right")
                                    .pos(border_tr_pos)
                                    .width(.px(6))
                                    .height(.px(6))
                                    .border(border_tr)
                                    .children({});

                                const border_bl: Vapor.Types.Border = if (!is_hovered) .sharp(.{ .top = 1, .right = 1 }, .palette(.tint)) else .sharp(.{ .bottom = 1, .left = 1 }, .darken(.palette(.tint), 0.5));
                                const border_bl_pos: Vapor.Types.Position = if (!is_hovered) .bl(.px(-6), .px(-6), .absolute) else .bl(.px(-1), .px(-1), .absolute);

                                Row()
                                    .id("nav-button-bottom-left")
                                    .pos(border_bl_pos)
                                    .width(.px(6))
                                    .height(.px(6))
                                    .border(border_bl)
                                    .children({});

                                const border_br: Vapor.Types.Border = if (!is_hovered) .sharp(.{ .top = 1, .left = 1 }, .palette(.tint)) else .sharp(.{ .bottom = 1, .right = 1 }, .darken(.palette(.tint), 0.5));
                                const border_br_pos: Vapor.Types.Position = if (!is_hovered) .br(.px(-6), .px(-6), .absolute) else .br(.px(-1), .px(-1), .absolute);

                                Row()
                                    .id("nav-button-bottom-right")
                                    .pos(border_br_pos)
                                    .width(.px(6))
                                    .height(.px(6))
                                    .border(border_br)
                                    .children({});
                            } else {
                                Vapor.Null();
                            }

                            Row()
                                .height(.px(40))
                                .width(.px(40))
                                .layout(.center)
                                .children({
                                Icon(nav_item.icon())
                                    .font(14, 100, if (nav_item == selected_nav) .white else Theme.text_secondary)
                                    .end();
                            });

                            Stack()
                                .width(.percent(100))
                                .layout(.left_center)
                                .children({
                                Text(nav_item.label())
                                    .layout(.left_center)
                                    .animationEnter("opaque-fade-in")
                                    .animationExit("opaque-fade-out")
                                    .fontFamily(font_family)
                                    .font(14, 100, if (is_active) .white else Theme.text_secondary)
                                    .end();
                            });
                        });
                    }
                });

                const is_active = selected_nav == .settings;
                const nav_item = NavItem.settings;
                Vapor.Button(openSettings, .{})
                    .attribute("aria-current", if (is_active) "page" else "false")
                    .pos(.relative)
                    .layout(.left_center)
                    .spacing(12)
                    .width(.percent(100))
                    .height(.px(40))
                    .pointer()
                    .duration(150)
                    .background(if (is_active) .transparentize(.palette(.tint), 1) else .transparent)
                    .hover(.{
                        // .color_mix = if (is_active) .darken(.background_color, .palette(.tint), 0.5) else .darken(.background_color, .palette(.highlight_color), 0),
                        .background = if (is_active) .darken(.palette(.tint), 0.5) else .palette(.highlight_color),
                    })
                    .onHover(onHoverNav, .{is_active})
                    .children({
                    if (is_active) {
                        const border_tl: Vapor.Types.Border = if (!is_hovered) .sharp(.{ .bottom = 1, .right = 1 }, .palette(.tint)) else .sharp(.{ .top = 1, .left = 1 }, .darken(.palette(.tint), 0.5));
                        const border_tl_pos: Vapor.Types.Position = if (!is_hovered) .tl(.px(-6), .px(-6), .absolute) else .tl(.px(-1), .px(-1), .absolute);
                        Row()
                            .id("nav-button-top-left")
                            .pos(border_tl_pos)
                            .width(.px(6))
                            .height(.px(6))
                            .border(border_tl)
                            .children({});

                        const border_tr: Vapor.Types.Border = if (!is_hovered) .sharp(.{ .bottom = 1, .left = 1 }, .palette(.tint)) else .sharp(.{ .top = 1, .right = 1 }, .darken(.palette(.tint), 0.5));
                        const border_tr_pos: Vapor.Types.Position = if (!is_hovered) .tr(.px(-6), .px(-6), .absolute) else .tr(.px(-1), .px(-1), .absolute);

                        Row()
                            .id("nav-button-top-right")
                            .pos(border_tr_pos)
                            .width(.px(6))
                            .height(.px(6))
                            .border(border_tr)
                            .children({});

                        const border_bl: Vapor.Types.Border = if (!is_hovered) .sharp(.{ .top = 1, .right = 1 }, .palette(.tint)) else .sharp(.{ .bottom = 1, .left = 1 }, .darken(.palette(.tint), 0.5));
                        const border_bl_pos: Vapor.Types.Position = if (!is_hovered) .bl(.px(-6), .px(-6), .absolute) else .bl(.px(-1), .px(-1), .absolute);

                        Row()
                            .id("nav-button-bottom-left")
                            .pos(border_bl_pos)
                            .width(.px(6))
                            .height(.px(6))
                            .border(border_bl)
                            .children({});

                        const border_br: Vapor.Types.Border = if (!is_hovered) .sharp(.{ .top = 1, .left = 1 }, .palette(.tint)) else .sharp(.{ .bottom = 1, .right = 1 }, .darken(.palette(.tint), 0.5));
                        const border_br_pos: Vapor.Types.Position = if (!is_hovered) .br(.px(-6), .px(-6), .absolute) else .br(.px(-1), .px(-1), .absolute);

                        Row()
                            .id("nav-button-bottom-right")
                            .pos(border_br_pos)
                            .width(.px(6))
                            .height(.px(6))
                            .border(border_br)
                            .children({});
                    } else {
                        Vapor.Null();
                    }

                    Row()
                        .height(.px(40))
                        .width(.px(40))
                        .layout(.center)
                        .children({
                        Icon(nav_item.icon())
                            .font(14, 100, if (nav_item == selected_nav) .white else Theme.text_secondary)
                            .end();
                    });

                    Stack()
                        .width(.percent(100))
                        .layout(.left_center)
                        .children({
                        Text(nav_item.label())
                            .layout(.left_center)
                            .animationEnter("opaque-fade-in")
                            .animationExit("opaque-fade-out")
                            .fontFamily(font_family)
                            .font(14, 100, if (is_active) .white else Theme.text_secondary)
                            .end();
                    });
                });
            }
        });
    });
}

pub fn renderHeader() void {
    Row()
        .width(.percent(100))
        .background(.palette(.tint))
        .padding(.xy(28, 6))
        .responsive(.mobile, .{ .padding = .xy(8, 6) })
        .layout(.x_between_center)
        .pos(.relative)
        .children({
        Vapor.Spacer(16)
            .pos(.tl(.percent(80), .percent(0), .absolute))
            .layer(Vapor.Types.BackgroundLayer.line(2, 4, .diagonal_up, .palette(.text_color)))
            .width(.percent(30))
            .end();
        Vapor.Spacer(48)
            .pos(.tl(.percent(0), .percent(1), .absolute))
            .border(.sharp(.{ .bottom = 1, .left = 1, .right = 1 }, .palette(.background)))
            .width(.percent(40))
            .end();
        // Left: Title
        Row()
            .spacing(4)
            .layout(.left_center)
            .padding(.horizontal(12))
            .responsive(.mobile, .{ .padding = .all(0) })
            .children({
            Button(togglePhoneMenu, .{})
                .id("nav-menu-button")
                .showOn(.mobile)
                .ariaLabel("Menu")
                .ariaExpanded(phone_menu_open)
                .ariaControls("nav-rail")
                .background(.transparent)
                .width(.px(40))
                .height(.px(40))
                .layout(.center)
                .pointer()
                .children({
                Icon(.list)
                    .font(22, 400, .palette(.background))
                    .end();
            });
            Text(selected_nav.label())
                .font(18, 100, .palette(.background))
                .end();
        });

        // Right: Controls
        Row()
            .layout(.right_center)
            .spacing(12)
            .children({
            Button(toggleTheme, .{})
                .ariaLabel("Switch theme")
                .background(.palette(.background))
                .width(.px(40))
                .height(.px(40))
                .layout(.center)
                .pointer()
                .children({
                Icon(.cloud_moon)
                    .inheritHover(&.{.text_color})
                    .font(18, 700, .palette(.text_color))
                    .end();
            });

            if (selected_nav == .router) {
                Button(Router.toggleView, .{})
                    .ariaLabel(if (Router.view == .global) "Switch to the multi view" else "Switch to the global view")
                    .background(.palette(.background))
                    .width(.px(40))
                    .height(.px(40))
                    .layout(.center)
                    .pointer()
                    .children({
                    Icon(if (Router.view == .global) .global else .router)
                        .inheritHover(&.{.text_color})
                        .font(18, 700, .palette(.text_color))
                        .end();
                });
            }
        });
    });
}
