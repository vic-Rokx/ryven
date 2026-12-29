//! The app's shell: the navigation rail down the left, expanded on hover
//! and behind a menu button on phones, and the header above each page,
//! with the database picker when the config file keeps more than one.
//! `Theme` is the palette the pages share.
const std = @import("std");
const Vapor = @import("vapor");
const Text = Vapor.Text;
const Row = Vapor.Row;
const Stack = Vapor.Stack;
const Icon = Vapor.Icon;
const Button = Vapor.Button;
const toggleTheme = @import("theme").toggleTheme;
const Router = @import("../router/Router.zig");
const Toast = @import("opaque-ui").Toast;
const backend = @import("../backend.zig");
const font_family: []const u8 = "Barlow";

const NavItem = enum {
    overview,
    queries,
    sessions,
    advisors,
    roles,
    wal,
    errors,
    database,
    extensions,
    sql_editor,
    router,

    pub fn label(self: NavItem) []const u8 {
        return switch (self) {
            .overview => "Overview",
            .queries => "Queries",
            .sessions => "Sessions",
            .advisors => "Advisors",
            .roles => "Roles",
            .wal => "WAL",
            .errors => "Errors",
            .database => "Database",
            .extensions => "Extensions",
            .sql_editor => "Sql Editor",
            .router => "API Tester",
        };
    }

    pub fn route(self: NavItem) []const u8 {
        return switch (self) {
            .overview => "/",
            .queries => "/queries",
            .sessions => "/sessions",
            .advisors => "/advisors",
            .roles => "/roles",
            .wal => "/wal",
            .errors => "/errors",
            .database => "/database",
            .extensions => "/extensions",
            .sql_editor => "/sql_editor",
            .router => "/router",
        };
    }

    pub fn icon(self: NavItem) Vapor.IconTokens {
        return switch (self) {
            .overview => .camera2,
            .queries => .speedometer2,
            .sessions => .people,
            .advisors => .lightbulb,
            .roles => .shield_check,
            .wal => .clock_history,
            .errors => .bug,
            .database => .database,
            .extensions => .plugin,
            .sql_editor => .braces,
            .router => .send,
        };
    }

    /// The item for `path`; any other path is the overview's.
    pub fn fromPath(path: []const u8) NavItem {
        for (std.enums.values(NavItem)) |item| {
            if (std.mem.eql(u8, path, item.route())) return item;
        }
        return .overview;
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
    pub const warning = Vapor.Types.Color.hex("#F5590B");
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

pub fn renderNavigation() void {
    const path = Vapor.currentPath();
    selected_nav = NavItem.fromPath(path);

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
                            Row()
                                .height(.px(40))
                                .width(.px(40))
                                .layout(.center)
                                .children({
                                Icon(nav_item.icon())
                                    .font(14, 100, if (nav_item == selected_nav) .palette(.background) else Theme.text_secondary)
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
                                    .font(14, 100, if (is_active) .palette(.background) else Theme.text_secondary)
                                    .end();
                            });

                            // The corners last, so the icon and the label
                            // keep their places as the item is chosen or
                            // left. Drawn first, they moved both when they
                            // went: the label's box became the icon's, and
                            // the label, fading out in it, pushed the icon
                            // right for a moment.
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
                        });
                    }
                });
            }
        });
    });
}

// ── Which database ──────────────────────────────────────────────────────

/// One of `GET /connections`: a config file's connection (`name`), or the
/// one given as a URL (`name` null).
const Listed = struct { name: ?[]const u8 = null, url: []const u8 = "", current: bool = false };

/// The databases the picker offers, from the backend.
var listed: []const Listed = &.{};
var listed_arena: ?std.heap.ArenaAllocator = null;
var picking = false;
var switching = false;

fn loadConnections() void {
    Vapor.fetch(backend.url("/connections"), .{
        .method = .GET,
        .use_credentials = true,
    }).handle(takeConnections, .{});
}

fn takeConnections(result: Vapor.Fetch.Result) void {
    const body = switch (result) {
        .ok => |resp| resp.body,
        .err => return,
    };
    if (listed_arena == null) listed_arena = .init(Vapor.lib.allocator_global);
    const arena = &listed_arena.?;
    _ = arena.reset(.retain_capacity);
    const Parsed = struct { connections: []const Listed = &.{} };
    const parsed = std.json.parseFromSliceLeaky(Parsed, arena.allocator(), body, .{ .ignore_unknown_fields = true }) catch return;
    listed = parsed.connections;
}

/// Opening it reads the list again: a connection kept since (`ryven
/// add`) shows.
fn togglePicker() void {
    picking = !picking;
    if (picking) loadConnections();
}

fn closePickerOnEscape(evt: *Vapor.Event) void {
    if (std.mem.eql(u8, evt.key(), "Escape")) picking = false;
}

/// Whether this is Ryven.app, with a server of its own.
fn ownServer() bool {
    return backend.MacServer != void and backend.MacServer.phase != null;
}

fn useConnection(index: usize) void {
    const c = listed[index];
    picking = false;
    if (c.current or switching) return;
    if (backend.MacServer != void and ownServer()) return backend.MacServer.use(c.name);
    switching = true;
    Vapor.fetch(backend.url("/connections/use"), .{
        .method = .POST,
        .use_credentials = true,
        .body = c.name orelse "",
    }).handle(switched, .{});
}

/// The page loads again, so every page reads the new database afresh.
fn switched(result: Vapor.Fetch.Result) void {
    switching = false;
    switch (result) {
        .ok => {
            const path = Vapor.currentPath();
            Vapor.redirect(if (path.len > 0) path else "/");
        },
        .err => |resp| Toast.err(.{
            .title = "Could not switch",
            .description = if (resp.kind == .http) resp.body else "The backend could not be reached",
        }),
    }
}

/// Its name in the config file, else its database's.
fn shortName(c: Listed) []const u8 {
    if (c.name) |name| return name;
    const slash = std.mem.lastIndexOfScalar(u8, c.url, '/') orelse return c.url;
    return c.url[slash + 1 ..];
}

fn Picker() void {
    const shown = for (listed) |c| {
        if (c.current) break c;
    } else listed[0];
    Stack()
        .pos(.relative)
        .onEvent(.keydown, closePickerOnEscape, .{})
        .children({
        Button(togglePicker, .{})
            .id("connection-picker")
            .ariaLabel("Switch database")
            .ariaExpanded(picking)
            .background(.palette(.background))
            .height(.px(40))
            .padding(.horizontal(12))
            .layout(.center)
            .spacing(8)
            .pointer()
            .children({
            Icon(.database).font(16, 400, .palette(.text_color)).end();
            // On a phone the header has room for the icon alone.
            Text(if (switching) "Switching…" else shortName(shown))
                .hideOn(.mobile)
                .font(14, 400, .palette(.text_color))
                .maxWidth(.px(180))
                .ellipsis(.dot)
                .end();
            Icon(if (picking) .chevron_up else .chevron_down).font(12, 400, .palette(.text_color)).end();
        });
        if (picking) Stack()
            .pos(.tr(.px(44), .px(0), .absolute))
            .zIndex(1000)
            // On a phone, within the screen.
            .width(.px(340))
            .inlineStyle("width: min(340px, calc(100vw - 32px));", .{})
            .background(.palette(.background))
            .border(.thin(.palette(.text_color)))
            .padding(.all(4))
            .children({
            for (listed, 0..) |c, i| {
                Button(useConnection, .{i})
                    .ariaLabel(shortName(c))
                    .attribute("aria-current", if (c.current) "true" else "false")
                    .width(.percent(100))
                    .padding(.xy(12, 10))
                    .background(.transparent)
                    .layout(.left_center)
                    .spacing(10)
                    .pointer()
                    .textColor(.palette(.text_color))
                    .hover(.{ .background = .palette(.highlight_color) })
                    .children({
                    Stack()
                        .spacing(2)
                        .width(.grow)
                        .layout(.top_left)
                        .children({
                        Text(shortName(c)).layout(.left_center).font(14, 500, null).end();
                        Text(c.url)
                            .layout(.left_center)
                            .fontFamily("IBM Plex Mono,monospace")
                            .font(11, 300, Theme.text_muted)
                            .maxWidth(.percent(100))
                            .ellipsis(.dot)
                            .end();
                    });
                    if (c.current) Icon(.check).font(16, 400, null).end();
                });
            }
            if (backend.MacServer != void and ownServer()) {
                Button(backend.MacServer.change, .{})
                    .ariaLabel("Another database")
                    .width(.percent(100))
                    .padding(.xy(12, 10))
                    .background(.transparent)
                    .layout(.left_center)
                    .pointer()
                    .textColor(.palette(.text_color))
                    .hover(.{ .background = .palette(.highlight_color) })
                    .children({
                    Text("Another database…").font(14, 500, null).end();
                });
            } else Text("Keep another with: ryven add NAME postgres://…")
                .font(12, 300, Theme.text_muted)
                .padding(.xy(12, 8))
                .end();
        });
    });
}

pub fn renderHeader() void {
    Row()
        .onMount(loadConnections, .{})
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
            if (listed.len > 1 or (listed.len > 0 and ownServer())) Picker();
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
            // The API tester's two layouts: one request, or several.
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
