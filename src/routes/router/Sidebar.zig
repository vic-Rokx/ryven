const std = @import("std");
const Vapor = @import("vapor");

const Opaque = @import("opaque-ui");
const Tabs = Opaque.Tabs;
const Field = Opaque.Field;
const Alert = Opaque.Alert;
const Icon = Vapor.Icon;
const Box = Vapor.Box;
const Stack = Vapor.Stack;
const Text = Vapor.Text;
const Row = Vapor.Row;
const Button = Vapor.Button;

const RequestStore = @import("RequestStore.zig");
const HistoryPanel = @import("HistoryPanel.zig");
const Theme = @import("../acorn/Shell.zig").Theme;

// ── State ────────────────────────────────────────────────────────────

var filtered_tabs: Vapor.Array([]const u8) = undefined;
var search_query: []const u8 = "";
var sidebar_index: usize = 0;
var editDialog: Alert = .{ .border = .thin(.palette(.text_color)), .content = Dialog, .on_enter = saveAndClose };
var areYouSureDialog: Alert = .{ .border = .thin(.palette(.text_color)), .content = AreYouSureDialog, .on_close = toggleMenu, .on_enter = deleteTabAndClose };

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
    context_menu.selected = "";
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
    areYouSureDialog.close();
    editDialog.close();
}

fn toggleMenu() void {
    context_menu.visible = !context_menu.visible;
}

fn closeMenu() void {
    context_menu.visible = false;
}

fn saveAndClose(_: *Alert) void {
    RequestStore.updateTitle(selected_title, edited_title);
    editDialog.close();
    filterTabs();
}

fn deleteTabAndClose(_: *Alert) void {
    deleteTab(context_menu.selected);
    areYouSureDialog.close();
    context_menu.selected = "";
    closeMenu();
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
            Button(cancelAndClose, .{})
                .padding(.xy(8, 4))
                .textColor(.palette(.text_color))
                .hover(.{ .background = .palette(.text_color), .text_color = .palette(.background) })
                .children({
                Text("Cancel")
                    .fontFamily("IBM Plex Sans,monospace")
                    .fontSize(14)
                    .end();
            });
            Button(saveAndClose, .{&editDialog})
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

fn AreYouSureDialog(_: *Alert) void {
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
            Text("Are you sure you want to delete this request?")
                .font(16, 300, .palette(.text_color))
                .end();
        });
        Box()
            .width(.expand)
            .spacing(16)
            .layout(.right_center)
            .children({
            Button(deleteTabAndClose, .{&areYouSureDialog})
                .padding(.xy(8, 4))
                .textColor(.palette(.text_color))
                .hover(.{ .background = .palette(.text_color), .text_color = .palette(.background) })
                .children({
                Text("Delete")
                    .fontFamily("IBM Plex Sans,monospace")
                    .fontSize(14)
                    .end();
            });
            Button(cancelAndClose, .{})
                .padding(.xy(8, 4))
                .textColor(.palette(.text_color))
                .hover(.{ .background = .palette(.text_color), .text_color = .palette(.background) })
                .children({
                Text("Cancel")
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
        .GET => .palette(.text_color),
        .POST => .palette(.tint),
        .PUT => .palette(.tint),
        .DELETE => .palette(.danger),
        .PATCH => .palette(.tint),
    };
}

// ── Request List ─────────────────────────────────────────────────────

const ContextMenu = struct {
    visible: bool = false,
    binded: Vapor.Element = .{},
    x: f32 = 0,
    y: f32 = 0,
    selected: []const u8 = "",
};
var context_menu: ContextMenu = .{};

fn openMenu(item: []const u8, evt: *Vapor.Event) void {
    evt.preventDefault();
    const y = evt.pageY();
    const x = evt.pageX();
    context_menu.visible = true;
    context_menu.x = x;
    context_menu.y = y;
    context_menu.selected = item;
}

fn selectedRequestIndex() ?usize {
    return RequestStore.indexByTitle(context_menu.selected);
}

fn renderContextAction(comptime on_click: anytype, label: []const u8) void {
    Button(on_click, .{})
        .pointer()
        .width(.percent(100))
        .padding(.xy(8, 6))
        .layout(.left_center)
        .hover(.{
            .background = .palette(.highlight_color),
        })
        .children({
        Text(label)
            .fontSize(14)
            .end();
    });
}

fn renameSelected() void {
    if (context_menu.selected.len == 0) return;
    edited_title = context_menu.selected;
    selected_title = context_menu.selected;
    closeMenu();
    editDialog.open();
}

fn duplicateSelected() void {
    if (selectedRequestIndex()) |idx| {
        RequestStore.duplicateRequest(idx);
        filterTabs();
    }
    closeMenu();
}

fn closeSelected() void {
    if (context_menu.selected.len == 0) return;
    RequestStore.closeByTitle(context_menu.selected);
    filterTabs();
    closeMenu();
}

fn closeOthersSelected() void {
    if (context_menu.selected.len == 0) return;
    RequestStore.closeOthersByTitle(context_menu.selected);
    filterTabs();
    closeMenu();
}

fn copyUrlSelected() void {
    if (selectedRequestIndex()) |idx| {
        Vapor.Clipboard.copy(RequestStore.items()[idx].url);
    }
    closeMenu();
}

fn copyAsCurlSelected() void {
    if (selectedRequestIndex()) |idx| {
        const req = RequestStore.items()[idx];
        var cmd = Vapor.frame.fmt("curl -X {s} '{s}'", .{ req.method.label(), req.url });
        for (req.header_list.items()) |h| {
            if (!h.enabled) continue;
            cmd = Vapor.frame.fmt("{s} -H '{s}: {s}'", .{ cmd, h.key, h.value });
        }
        if (req.body.len > 0) {
            cmd = Vapor.frame.fmt("{s} --data-raw '{s}'", .{ cmd, req.body });
        }
        Vapor.Clipboard.copy(cmd);
    }
    closeMenu();
}

fn formatJsonSelected() void {
    if (selectedRequestIndex()) |idx| {
        const editor = RequestStore.body_editors.items[idx];
        editor.setTextAutoFmt(editor.text);
        RequestStore.updateBody(idx, editor.text);
    }
    closeMenu();
}

fn resetBodySelected() void {
    if (selectedRequestIndex()) |idx| {
        const editor = RequestStore.body_editors.items[idx];
        editor.text = "";
        editor.recompile();
        RequestStore.updateBody(idx, "");
    }
    closeMenu();
}

fn RequestList() void {
    Stack()
        .width(.expand)
        .spacing(8)
        .scroll(.scrollY())
        .padding(.{ .bottom = 16 })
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
                .onEvent(.click, changeTab, .{item})
                .onEvent(.dblclick, editTitle, .{item})
                .onEvent(.rightclick, openMenu, .{item})
                .role(.tab)
                .tabIndex(0)
                .width(.expand)
                .border(.thin(.palette(.text_color)))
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
                        // .background(.{ .color = methodColor(method) })
                        .radius(.all(2))
                        .children({
                        Text(method.label())
                            .font(11, 600, method.color())
                            .end();
                    });
                    Text(item)
                        .fontSize(13)
                        .fontFamily("IBM Plex Mono,monospace")
                        .end();
                });
                Vapor.Box()
                    .role(.button)
                    .onEvent(.click, deleteTabEvent, .{item})
                    .pointer()
                    .children({
                    Icon(.x_lg)
                        .fontSize(12)
                        .end();
                });
            });
        }
        if (context_menu.visible) {
            Button(toggleMenu, .{})
                .layout(.top_left)
                .pos(.tl(.px(0), .px(0), .fixed))
                .zIndex(999)
                .background(.transparent)
                .size(.full)
                .children({
                Stack()
                    .shadow(.glow(2, .transparentize(.palette(.text_color), 0.05)))
                    .pos(.tl(.px(context_menu.y + 8), .px(context_menu.x + 8), .fixed))
                    .layout(.top_left)
                    .zIndex(1000)
                    .minWidth(.px(180))
                    .padding(.all(4))
                    .border(.thin(.palette(.text_color)))
                    .background(.palette(.background))
                    .spacing(8)
                    .children({
                    renderContextAction(renameSelected, "Rename...");
                    renderContextAction(duplicateSelected, "Duplicate");
                    renderContextAction(closeSelected, "Close");
                    renderContextAction(closeOthersSelected, "Close Others");
                    renderContextAction(copyUrlSelected, "Copy URL");
                    renderContextAction(copyAsCurlSelected, "Copy as cURL");
                    renderContextAction(formatJsonSelected, "Format JSON");
                    renderContextAction(resetBodySelected, "Reset Body");
                    Button(Alert.open, .{&areYouSureDialog})
                        .pointer()
                        .width(.percent(100))
                        .padding(.xy(8, 6))
                        .hover(.{
                            .background = .palette(.highlight_color),
                        })
                        .hoverText(.palette(.danger))
                        .children({
                        Row()
                            .layout(.left_center)
                            .spacing(8)
                            .items(.{
                            Icon(.trash)
                                .fontSize(14),
                            Text("Delete")
                                .fontSize(14),
                        });
                    });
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
        .width(.expand)
        .spacing(8)
        .layout(.x_between_center)
        .children({
        Vapor.TextFmt("{{{s}}}", .{Vapor.utils.toLowerCase(name, .frame)})
            .ellipsis(.dot)
            .pointer()
            .fontFamily("IBM Plex Sans,monospace")
            .font(16, 300, if (is_active) Theme.text else Theme.text_secondary)
            .end();
        Button(closeTab, .{name})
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
    areYouSureDialog.render();
}
