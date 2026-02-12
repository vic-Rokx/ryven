const std = @import("std");
const Vapor = @import("vapor");

const Opaque = @import("../../components/Opaque.zig");
const Tabs = Opaque.Tabs;
const Field = Opaque.Field;
const Alert = Opaque.Alert;
const Icon = Vapor.Icon;
const Box = Vapor.Box;
const Stack = Vapor.Stack;
const Text = Vapor.Text;

const RequestStore = @import("RequestStore.zig");
const HistoryPanel = @import("HistoryPanel.zig");
const Theme = @import("../acorn/Dashboard.zig").Theme;

// ── State ────────────────────────────────────────────────────────────

var filtered_tabs: Vapor.Array([]const u8) = undefined;
var search_query: []const u8 = "";
var sidebar_index: usize = 0;
var editDialog: Alert = .{ .border = .simple(.palette(.text_color)), .content = Dialog, .on_enter = saveAndClose };

// ── Lifecycle ────────────────────────────────────────────────────────

pub fn init(allocator: std.mem.Allocator) void {
    filtered_tabs = Vapor.Array([]const u8).init(allocator);
    filterTabs();
}

pub fn tabItems() [][]const u8 {
    return RequestStore.openedTitles();
}

pub fn currentTabDefault() []const u8 {
    return RequestStore.currentRequest().title;
}

// ── Tab Mutations ────────────────────────────────────────────────────

pub fn addTab() void {
    _ = RequestStore.addRequest();
    filterTabs();
}

pub fn deleteTab(name: []const u8) void {
    RequestStore.removeByTitle(name);
    filterTabs();
}

pub fn deleteTabEvent(name: []const u8, evt: *Vapor.Event) void {
    evt.stopPropagation();
    RequestStore.removeByTitle(name);
    filterTabs();
}

pub fn changeTab(tab: []const u8, _: *Vapor.Event) void {
    RequestStore.selectByTitle(tab);
}

pub fn closeTab(tab: []const u8) void {
    RequestStore.closeByTitle(tab);
}

pub fn reparseRequest(tabPtr: *Tabs) void {
    RequestStore.selectByOpenedIndex(tabPtr.selected_index);
}

// ── Search ───────────────────────────────────────────────────────────

fn onSearch(evt: *Vapor.Event) void {
    search_query = evt.text();
    filterTabs();
}

fn filterTabs() void {
    filtered_tabs.clearRetainingCapacity();
    for (RequestStore.items()) |item| {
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

// ── Edit Dialog ──────────────────────────────────────────────────────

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
    RequestStore.updateTitle(selected_title, edited_title);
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
            Text("Edit Request Name")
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
            Vapor.ButtonCtx(cancelAndClose, .{})
                .padding(.xy(8, 4))
                .textColor(.palette(.text_color))
                .hover(.{ .background = .palette(.text_color), .text_color = .palette(.background) })
                .children({
                Text("Cancel")
                    .fontFamily("IBM Plex Sans,monospace")
                    .fontSize(14)
                    .end();
            });
            Vapor.ButtonCtx(saveAndClose, .{&editDialog})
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

// ── Method Color ─────────────────────────────────────────────────────

fn methodColor(method: RequestStore.Method) Vapor.Types.Color {
    return switch (method) {
        .GET => .hex("#10b981"),
        .POST => .hex("#3b82f6"),
        .PUT => .hex("#f59e0b"),
        .DELETE => .hex("#ef4444"),
    };
}

// ── Request List ─────────────────────────────────────────────────────

fn RequestList() void {
    Stack()
        .width(.expand)
        .spacing(8)
        .scroll(.scroll_y())
        .padding(.b(16))
        .children({
        for (filtered_tabs.items) |item| {
            // Find the request to get its method
            var method: RequestStore.Method = .GET;
            for (RequestStore.items()) |req| {
                if (std.mem.eql(u8, req.title, item)) {
                    method = req.method;
                    break;
                }
            }

            Vapor.Box()
                .onEventCtx(.click, changeTab, .{item})
                .onEventCtx(.dblclick, editTitle, .{item})
                .role(.tab)
                .tabIndex(0)
                .width(.expand)
                .border(.simple(.palette(.text_color)))
                .padding(.xy(12, 8))
                .textColor(.palette(.text_color))
                .layout(.left_center)
                .pointer()
                .hover(.{
                    .background = .palette(.tint),
                    .text_color = .palette(.background),
                })
                .children({
                Box()
                    .spacing(6)
                    .layout(.left_center)
                    .width(.expand)
                    .children({
                    // Method badge
                    Box()
                        .padding(.xy(4, 1))
                        .background(.{ .color = methodColor(method) })
                        .radius(.all(2))
                        .children({
                        Text(method.label())
                            .font(9, 600, .hex("#ffffff"))
                            .fontFamily("IBM Plex Mono,monospace")
                            .end();
                    });
                    Text(item)
                        .fontSize(13)
                        .fontFamily("IBM Plex Mono,monospace")
                        .end();
                });
                Vapor.Box()
                    .role(.button)
                    .onEventCtx(.click, deleteTabEvent, .{item})
                    .pointer()
                    .children({
                    Icon(.x_lg)
                        .fontSize(12)
                        .end();
                });
            });
        }
    });
}

// ── Tab Trigger Components ───────────────────────────────────────────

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
        Vapor.ButtonCtx(closeTab, .{name})
            .size(.px(24))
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

// ── Render ───────────────────────────────────────────────────────────

pub fn render() void {
    Stack()
        .width(.expand)
        .height(.expand)
        .padding(.horizontal(12))
        .spacing(4)
        .children({
        Stack()
            .width(.percent(100))
            .children({
            Box()
                .width(.percent(100))
                .padding(.xy(12, 8))
                .layout(.center)
                .spacing(8)
                .children({
                sidebar_index = Tabs.create("router-sidebar-tabs", &.{ "Requests", "History" })
                    .Trigger(BracketComponent);
            });
        });

        Field.create(.{ .label = "Search...", .value = .{ .string = &search_query }, .on_change = onSearch })
            .Component(FieldComp);

        Vapor.Spacer(4)
            .layer(.line(2, 4, .diagonal_up, .palette(.border_color_light)))
            .end();

        switch (sidebar_index) {
            0 => RequestList(),
            1 => HistoryPanel.render(),
            else => {},
        }
    });
    editDialog.render();
}
