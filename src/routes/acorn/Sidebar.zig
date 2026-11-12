const std = @import("std");
const Vapor = @import("vapor");

const Opaque = @import("opaque-ui");
const Tabs = Opaque.Tabs;
const Field = Opaque.Field;
const Icon = Vapor.Icon;
const Box = Vapor.Box;
const Stack = Vapor.Stack;
const Text = Vapor.Text;
const Alert = Opaque.Alert;

const QueryStore = @import("QueryStore.zig");
const SchemaPanel = @import("SchemaPanel.zig");
const HistoryPanel = @import("HistoryPanel.zig");
const Theme = @import("Overview.zig").Theme;

// ── State ────────────────────────────────────────────────────────────
// No more `tabs` array — QueryStore is the single source of truth.
// We only keep: filtered list for sidebar search, and search query.

var filtered_tabs: Vapor.Array([]const u8) = undefined;
var search_query: []const u8 = "";
var sidebar_index: usize = 0;
var editDialog: Alert = .{ .border = .thin(.palette(.text_color)), .content = Dialog, .on_enter = saveAndClose };

// ── Lifecycle ────────────────────────────────────────────────────────

pub fn init(allocator: std.mem.Allocator) void {
    filtered_tabs = Vapor.Array([]const u8).init(allocator);
    filterTabs();
}

/// Returns opened query titles for the tab bar widget.
pub fn tabItems() [][]const u8 {
    return QueryStore.openedTitles();
}

/// Returns the title of the currently selected query (for Tabs.default()).
pub fn currentTabDefault() []const u8 {
    return QueryStore.currentQuery().title;
}

// ── Tab Mutations ────────────────────────────────────────────────────

pub fn addTab() void {
    _ = QueryStore.addQuery();
    filterTabs();
}

pub fn deleteTab(name: []const u8) void {
    QueryStore.removeByTitle(name);
    filterTabs();
}

pub fn deleteTabEvent(name: []const u8, evt: *Vapor.Event) void {
    evt.stopPropagation();
    QueryStore.removeByTitle(name);
    filterTabs();
}

/// On a phone the sidebar takes the screen in place of the editor, from
/// the button beside the query tabs; choosing a query goes back.
pub var phone_open: bool = false;

pub fn togglePhone() void {
    phone_open = !phone_open;
}

pub fn changeTab(tab: []const u8, _: *Vapor.Event) void {
    QueryStore.selectByTitle(tab);
    phone_open = false;
}

pub fn closeTab(tab: []const u8) void {
    QueryStore.closeByTitle(tab);
}

pub fn reparseSql(tabPtr: *Tabs) void {
    // The Tabs widget gives us an index into the opened tabs list.
    // Map it back to the full queries list.
    QueryStore.selectByOpenedIndex(tabPtr.selected_index);
}

// ── Search ───────────────────────────────────────────────────────────

fn onSearch(evt: *Vapor.Event) void {
    search_query = evt.text();
    filterTabs();
}

fn filterTabs() void {
    filtered_tabs.clearRetainingCapacity();
    for (QueryStore.items()) |item| {
        if (std.ascii.indexOfIgnoreCase(item.title, search_query) != null) {
            filtered_tabs.append(item.title) catch unreachable;
        }
    }
}

// ── Field Component ──────────────────────────────────────────────────

fn FieldComp(field: *Field) Vapor.Builder(.pure) {
    const is_focused = field.is_focused;
    return Stack()
        .width(.percent(100))
        .spacing(8)
        .pos(.relative)
        .height(.px(32))
        .border(.sharp(.all(1), if (is_focused) .palette(.tint) else .palette(.border_color_light)))
        .background(field.background);
}

// ── Query List ───────────────────────────────────────────────────────

var edited_title: []const u8 = "";
var selected_title: []const u8 = "";

fn editTitle(item: []const u8, _: *Vapor.Event) void {
    edited_title = item;
    selected_title = item;
    editDialog.open();
}

fn cancelAndClose() void {
    editDialog.close();
}

fn saveAndClose(_: *Alert) void {
    QueryStore.update(selected_title, edited_title);
    editDialog.close();
    filterTabs();
}

fn Dialog(_: *Alert) void {
    Stack()
        .width(.px(400))
        .height(.px(300))
        .padding(.all(16))
        .layout(.y_between)
        .children({
        Stack()
            .width(.percent(100))
            .height(.expand)
            .spacing(16)
            .children({
            Text("Edit Title")
                .font(16, 300, .palette(.text_color))
                .end();
            Field.create(.{ .label = "Title", .value = .{ .string = &edited_title } })
                .Component(FieldComp);
        });
        Box()
            .width(.expand)
            .spacing(16)
            .layout(.right_center)
            .children({
            Vapor.Button(cancelAndClose, .{})
                .padding(.xy(8, 4))
                .textColor(.palette(.text_color))
                .hover(.{ .background = .palette(.text_color), .text_color = .palette(.background) })
                .children({
                Text("Cancel")
                    .fontFamily("IBM Plex Sans,monospace")
                    .fontSize(14)
                    .end();
            });
            Vapor.Button(saveAndClose, .{&editDialog})
                .padding(.xy(8, 4))
                .textColor(.palette(.text_color))
                .hover(.{ .background = .palette(.text_color), .text_color = .palette(.background) })
                .children({
                Text("Save")
                    .fontFamily("IBM Plex Sans,monospace")
                    .fontSize(14)
                    .end();
            });
        });
    });
}

fn QueryList() void {
    Stack()
        .width(.expand)
        .spacing(8)
        .scroll(.scrollY())
        .padding(.{ .bottom = 16 })
        .children({
        for (filtered_tabs.items) |item| {
            Vapor.Box()
                .onEvent(.click, changeTab, .{item})
                .onEvent(.dblclick, editTitle, .{item})
                .role(.tab) // accessibility
                .tabIndex(0) // keyboard focusable
                // .outline(.none, null)
                .width(.expand)
                .border(.thin(.palette(.text_color)))
                .padding(.xy(12, 8))
                .textColor(.palette(.text_color))
                .layout(.left_center)
                .pointer()
                .textColor(.palette(.text_color))
                .hover(.{
                    .background = .palette(.tint),
                    .text_color = .palette(.background),
                })
                .children({
                Box()
                    .spacing(4)
                    .layout(.left_center)
                    .width(.expand)
                    .children({
                    Icon(.filetype_sql)
                        .fontSize(14)
                        .end();
                    Text(item)
                        .fontSize(14)
                        .fontFamily("IBM Plex Mono,monospace")
                        .end();
                });
                Vapor.Box()
                    .role(.button) // accessibility
                    .onEvent(.click, deleteTabEvent, .{item})
                    .pointer()
                    .children({
                    Icon(.x_lg)
                        .fontSize(14)
                        .end();
                });
            });
        }
    });
}

// ── Render ───────────────────────────────────────────────────────────

pub fn render() void {
    Stack()
        .width(.expand)
        .responsive(.mobile, .{
            .size = .w(.percent(100)),
            .flex_type = if (phone_open) null else .hidden,
        })
        .height(.percent(100))
        .padding(.horizontal(12))
        .spacing(4)
        .children({
        Vapor.Button(togglePhone, .{})
            .showOn(.mobile)
            .ariaLabel("Back to the editor")
            .width(.percent(100))
            .layout(.left_center)
            .spacing(8)
            .padding(.xy(4, 10))
            .background(.transparent)
            .pointer()
            .children({
            Icon(.arrow_left).font(16, 300, .palette(.text_color)).end();
            Text("Editor").font(14, 300, .palette(.text_color)).end();
        });
        Stack()
            .width(.percent(100))
            .children({
            Box()
                .width(.percent(100))
                .padding(.xy(12, 8))
                .layout(.center)
                .spacing(8)
                .children({
                sidebar_index = Tabs.create("sidebar-tabs", &.{ "Queries", "History", "Schemas" })
                    .Trigger(BracketComponent);
            });
        });

        Field.create(.{ .label = "Search...", .value = .{ .string = &search_query }, .on_change = onSearch })
            .Component(FieldComp);

        Vapor.Spacer(4)
            .layer(.line(2, 4, .diagonal_up, .palette(.border_color_light)))
            .end();

        switch (sidebar_index) {
            0 => QueryList(),
            1 => HistoryPanel.render(),
            2 => SchemaPanel.render(),
            else => {},
        }
    });
    editDialog.render();
}

pub fn BracketComponent(_: *Tabs, name: []const u8, is_active: bool) void {
    Vapor.TextFmt("[{s}]", .{Vapor.utils.toLowerCase(name, .frame)})
        .pointer()
        .fontFamily("IBM Plex Sans,monospace")
        .font(16, 300, if (is_active) Theme.text else Theme.text_secondary)
        .end();
}

pub fn TriggerComponent(_: *Tabs, name: []const u8, is_active: bool) void {
    Box()
        .inlineStyle("min-width: 80px;", .{})
        .width(.expand)
        .layout(.x_between_center)
        .children({
        Vapor.TextFmt("{{{s}}}", .{Vapor.utils.toLowerCase(name, .frame)})
            .ellipsis(.dot)
            .pointer()
            .fontFamily("IBM Plex Sans,monospace")
            .font(16, 300, if (is_active) Theme.text else Theme.text_secondary)
            .end();
        Vapor.Button(closeTab, .{name})
            .size(.squarePx(24))
            .pointer()
            .textColor(.palette(.border_color_light))
            .hover(.{ .text_color = .palette(.text_color) })
            .children({
            Icon(.x_lg)
                .fontSize(14)
                .end();
        });
    });
}
