const std = @import("std");
const Vapor = @import("vapor");
const Stack = Vapor.Stack;
const Text = Vapor.Text;
const Box = Vapor.Box;
const Icon = Vapor.Icon;
const ButtonCtx = Vapor.CtxButton;
const Opaque = @import("../../components/Opaque.zig");
const PopOver = Opaque.PopOver;
const Select = Opaque.Select;
const Tabs = Opaque.Tabs;
const Field = Opaque.Field;
const TextFmt = Vapor.TextFmt;
const Theme = @import("../acorn/Dashboard.zig").Theme;

const RequestStore = @import("RequestStore.zig");
const ResponseStore = @import("ResponseStore.zig");
const HistoryPanel = @import("HistoryPanel.zig");
const HeadersEditor = @import("HeadersEditor.zig");
const Sidebar = @import("Sidebar.zig");
const ReplayStore = @import("../error/ReplayStore.zig");

// ── View Toggle ──────────────────────────────────────────────────────

var view: View = .global;

const View = enum {
    global,
    multi,

    pub fn label(self: View) []const u8 {
        return switch (self) {
            .global => "Global",
            .multi => "Multi",
        };
    }
};

fn toggleView() void {
    view = if (view == .global) .multi else .global;
}

// ── Method Select ────────────────────────────────────────────────────

var method_select: Select(RequestStore.Method) = undefined;

// ── URL State ────────────────────────────────────────────────────────

fn onUrlChange(evt: *Vapor.Event) void {
    RequestStore.updateUrl(RequestStore.currentIndex(), evt.text());
}

fn onBodyChange(_: *Vapor.Event) void {
    const editor = RequestStore.currentBodyEditor();
    RequestStore.updateBody(RequestStore.currentIndex(), editor.text);
}

// ── Method sync ──────────────────────────────────────────────────────

fn syncMethodSelect() void {
    const req = RequestStore.currentRequest();
    // Find and select the matching method item in the dropdown
    for (method_select.groups.items) |*group| {
        for (group.items) |*item| {
            item.is_selected = (item.value == req.method);
            if (item.is_selected) {
                method_select._selected_item = item.*;
            }
        }
    }
}

fn onMethodSelect(select: *Select(RequestStore.Method), item: *Select(RequestStore.Method).Item) void {
    _ = select;
    RequestStore.updateMethod(RequestStore.currentIndex(), item.value);
}

// ── Lifecycle ────────────────────────────────────────────────────────

pub fn init() void {
    Vapor.Page(.{ .route = "/router" }, render, null);
    const allocator = Vapor.arena(.persist);

    RequestStore.init(allocator);
    ResponseStore.init(allocator);
    HistoryPanel.init(allocator);
    // HeadersEditor.init(allocator);
    Sidebar.init(allocator);

    method_select = Select(RequestStore.Method).fromItems(&.{
        .{ .value = .GET, .label = "GET" },
        .{ .value = .POST, .label = "POST" },
        .{ .value = .PUT, .label = "PUT" },
        .{ .value = .DELETE, .label = "DELETE" },
    });
    method_select.trigger = "GET";
    method_select.border = .sharp(.tblr(1, 1, 1, 1), .palette(.border_color_light));
    method_select.selected_border = .sharp(.tblr(1, 1, 1, 1), .palette(.tint));
    method_select.shadow = .{ .color = .transparent };
    method_select.on_select = onMethodSelect;
}

pub fn openErrorRequest(serialized_error: ?ReplayStore.SerRequest) void {
    if (serialized_error) |err| {
        Sidebar.addTab();
        const body = RequestStore.currentBodyEditor();
        const index = RequestStore.currentIndex();

        // Headers contain frame-scoped strings — must dupe into persist
        for (err.headers) |h| {
            RequestStore.addHeaderWithValues(index, h.key, h.value, h.enabled);
        }

        RequestStore.updateUrl(index, err.url);
        RequestStore.updateMethod(index, std.meta.stringToEnum(RequestStore.Method, err.method) orelse .GET);
        RequestStore.updateBody(index, err.body);

        body.setTextAutoFmt(err.body);
        RequestStore.selectByOpenedIndex(index);
    }
}

// ── Field Component ──────────────────────────────────────────────────

fn UrlFieldComp(field: *Field) Vapor.Builder(.pure) {
    const is_focused = field.is_focused;
    return Stack()
        .width(.percent(100))
        .spacing(8)
        .pos(.relative)
        .height(.px(36))
        .border(.sharp(.all(1), if (is_focused) .palette(.tint) else .palette(.border_color_light)))
        .background(field.background);
}

// ── Multi View Panel ─────────────────────────────────────────────────

fn Panel(req: *RequestStore.Request, index: usize) void {
    const title = req.title;
    Vapor.Section()
        .id(Vapor.fmtln("panel-{s}", .{title}))
        .direction(.column)
        .width(.expand)
        .spacing(16)
        .children({
        // Panel header
        Box()
            .layout(.x_between_center)
            .border(.bottom(1, .palette(.border_color_light)))
            .padding(.horizontal(16))
            .items(.{
            Box()
                .layout(.left_center)
                .spacing(8)
                .items(.{
                // Method badge
                Box()
                    .padding(.xy(6, 2))
                    .background(.{ .color = methodBadgeColor(req.method) })
                    .radius(.all(2))
                    .items(.{
                    Text(req.method.label())
                        .font(12, 600, .hex("#ffffff"))
                        .fontFamily("IBM Plex Mono,monospace"),
                }),
                Text(title)
                    .font(24, 100, .palette(.text_color)),
            }),
            ButtonCtx(toggleRequestVisibility, .{req})
                .pointer()
                .children({
                Icon(.eye)
                    .font(24, 300, .palette(.text_color))
                    .end();
            }),
        });

        // URL display
        Box()
            .pl(16)
            .width(.percent(100))
            .children({
            Text(if (req.url.len > 0) req.url else "(no URL)")
                .font(14, 300, .palette(.text_color))
                .fontFamily("IBM Plex Mono,monospace")
                .end();
        });

        // Body editor
        if (index < RequestStore.count()) {
            Box()
                .width(.percent(100))
                .pl(16)
                .children({
                const editor = RequestStore.body_editors.items[index];
                editor.render();
            });
        }
    });
}

fn toggleRequestVisibility(_: *RequestStore.Request) void {
    // Placeholder for future show/hide toggle in multi view
}

fn methodBadgeColor(method: RequestStore.Method) Vapor.Types.Color {
    return switch (method) {
        .GET => .hex("#10b981"),
        .POST => .hex("#3b82f6"),
        .PUT => .hex("#f59e0b"),
        .DELETE => .hex("#ef4444"),
        .PATCH => .hex("#8b5cf6"),
    };
}

// ── Tab Menu (for opened request tabs) ───────────────────────────────

fn MenuComponent(name: []const u8) void {
    Box()
        .padding(.xy(8, 4))
        .layout(.x_even_center)
        .spacing(4)
        .children({
        Vapor.ButtonCtx(Sidebar.deleteTab, .{name})
            .size(.px(32))
            .pointer()
            .hover(.{ .background = .palette(.tint), .text_color = .palette(.background) })
            .children({
            Icon(.trash)
                .fontSize(14)
                .end();
        });
    });
}

fn Menu(tabs_ptr: *Tabs, name: []const u8, is_active: bool) void {
    Opaque.Tooltip.create(.{
        .background = .palette(.background),
        .stroke_color = .palette(.border_color_light),
        .border = .simple(.palette(.border_color_light)),
    })
        .Trigger(Sidebar.TriggerComponent, .{ tabs_ptr, name, is_active })
        .Component(MenuComponent, .{name})
        .end();
}

// ── Response Panel ───────────────────────────────────────────────────

fn ResponsePanel() void {
    Stack()
        .width(.percent(100))
        .height(.expand)
        .children({

        // Response header bar
        var tab_index: usize = 0;
        Box()
            .width(.percent(100))
            .height(.px(40))
            .layout(.x_between_center)
            .border(.bottom(1, .palette(.border_color_light)))
            .padding(.horizontal(16))
            .children({

            // Left: tabs
            Box()
                .layout(.left_center)
                .spacing(16)
                .children({
                Text("Response")
                    .font(16, 100, .palette(.text_color)).end();
                tab_index = Tabs.create("response-tabs", &.{ "Body", "Headers" })
                    .Trigger(ResponseTabButton);
            });

            // Right: status info
            if (ResponseStore.response != null) {
                Box()
                    .layout(.right_center)
                    .spacing(12)
                    .children({
                    // Status code
                    Box()
                        .padding(.xy(6, 2))
                        .background(.{ .color = ResponseStore.statusColor() })
                        .radius(.all(2))
                        .children({
                        Vapor.TextFmt("{d}", .{ResponseStore.response.?.status_code})
                            .font(12, 600, .hex("#ffffff"))
                            .fontFamily("IBM Plex Mono,monospace")
                            .end();
                    });
                    // Timing
                    Text(ResponseStore.formatTiming())
                        .font(12, 300, .palette(.text_color))
                        .fontFamily("IBM Plex Mono,monospace")
                        .end();
                    // Size
                    Text(ResponseStore.formatSize())
                        .font(12, 300, .palette(.text_color))
                        .fontFamily("IBM Plex Mono,monospace")
                        .end();
                });
            } else if (ResponseStore.error_message != null) {
                Box()
                    .layout(.right_center)
                    .spacing(12)
                    .children({
                    // Status code
                    Box()
                        .padding(.xy(6, 2))
                        .background(.{ .color = ResponseStore.statusColor() })
                        .radius(.all(2))
                        .children({
                        Vapor.TextFmt("{d}", .{ResponseStore.error_message.?.code})
                            .font(12, 600, .hex("#ffffff"))
                            .fontFamily("IBM Plex Mono,monospace")
                            .end();
                    });
                    // // Timing
                    // Text(ResponseStore.formatTiming())
                    //     .font(12, 300, .palette(.text_color))
                    //     .fontFamily("IBM Plex Mono,monospace")
                    //     .end();
                    // // Size
                    // Text(ResponseStore.formatSize())
                    //     .font(12, 300, .palette(.text_color))
                    //     .fontFamily("IBM Plex Mono,monospace")
                    //     .end();
                });
            }
        });

        // Response content
        Box()
            .width(.percent(100))
            .height(.expand)
            .children({
            if (ResponseStore.requesting) {
                Box()
                    .width(.percent(100))
                    .height(.expand)
                    .layout(.center)
                    .children({
                    Text("Sending...")
                        .font(14, 300, .palette(.text_color))
                        .end();
                });
            } else if (ResponseStore.error_message) |err| {
                Stack()
                    .width(.percent(100))
                    .padding(.all(12))
                    .children({
                    TextFmt("Error ID: {s}", .{err.error_name})
                        .font(13, 300, .palette(.text_color))
                        .fontFamily("IBM Plex Mono,monospace")
                        .end();
                    TextFmt("Status Code: {d}", .{err.code})
                        .font(13, 300, .palette(.text_color))
                        .fontFamily("IBM Plex Mono,monospace")
                        .end();
                    TextFmt("{s}: {s}", .{ Vapor.utils.toUpperCase(err.error_kind, .frame), err.url })
                        .font(13, 300, .palette(.text_color))
                        .fontFamily("IBM Plex Mono,monospace")
                        .end();
                    TextFmt("Elapsed Time: {d}ms", .{err.elapsed_ms})
                        .font(13, 300, .palette(.text_color))
                        .fontFamily("IBM Plex Mono,monospace")
                        .end();
                    TextFmt("Message: {s}", .{err.message})
                        .font(13, 300, .palette(.text_color))
                        .fontFamily("IBM Plex Mono,monospace")
                        .end();
                });
            } else if (ResponseStore.response != null) {
                switch (tab_index) {
                    0 => renderResponseBody(),
                    1 => renderResponseHeaders(),
                    else => {},
                }
            } else {
                // Empty state
                Box()
                    .width(.percent(100))
                    .height(.expand)
                    .layout(.center)
                    .children({
                    Stack()
                        .spacing(8)
                        .layout(.center)
                        .children({
                        Icon(.send)
                            .font(32, 300, .palette(.border_color_light))
                            .end();
                        Text("Send a request to see the response")
                            .font(14, 300, .palette(.text_color))
                            .end();
                    });
                });
            }
        });
    });
}

fn ResponseTabButton(_: *Tabs, name: []const u8, is_active: bool) void {
    Box()
        .layout(.center)
        .minWidth(.px(60))
        .pos(.relative)
        .children({
        Vapor.TextFmt("{{{s}}}", .{Vapor.utils.toLowerCase(name, .frame)})
            .pointer()
            // .textDecoration(if (ResponseStore.error_message != null) .line_through else .none)
            .fontFamily("IBM Plex Sans,monospace")
            .font(14, 300, if (is_active) Theme.text else Theme.text_secondary)
            .end();
        // if (ResponseStore.error_message != null) {
        //     Vapor.Spacer(1)
        //         .width(.px(120))
        //         .end();
        // }
    });
}

fn renderResponseBody() void {
    const resp = ResponseStore.response orelse return;
    Box()
        .width(.percent(100))
        .height(.expand)
        .scroll(.scroll_y())
        .padding(.all(12))
        .children({
        // Show raw body text with monospace font
        Vapor.Text(resp.body)
            // .val(&resp.body)
            .width(.percent(100))
            .height(.expand)
            .fontFamily("IBM Plex Mono,monospace")
            .font(13, 300, .palette(.text_color))
            .background(.transparent)
            .end();
    });
}

fn renderResponseHeaders() void {
    const resp = ResponseStore.response orelse return;
    Stack()
        .width(.percent(100))
        .height(.expand)
        .padding(.all(12))
        .spacing(4)
        .scroll(.scroll_y())
        .children({
        if (resp.headers.len == 0) {
            Text("No headers")
                .font(14, 300, .palette(.text_color))
                .end();
        }
        for (resp.headers) |header| {
            Box()
                .width(.percent(100))
                .spacing(8)
                .layout(.left_center)
                .padding(.xy(0, 4))
                .border(.bottom(1, .palette(.border_color_light)))
                .children({
                Text(header.key)
                    .font(13, 500, .palette(.tint))
                    .fontFamily("IBM Plex Mono,monospace")
                    .end();
                Text(header.value)
                    .font(13, 300, .palette(.text_color))
                    .fontFamily("IBM Plex Mono,monospace")
                    .end();
            });
        }
    });
}

// ── Main Render ──────────────────────────────────────────────────────

fn render() void {
    syncMethodSelect();

    Box()
        .width(.percent(100))
        .height(.percent(100))
        .scroll(.none())
        .children({

        // ── Left sidebar ──
        Stack()
            .width(.percent(16))
            .height(.percent(100))
            .spacing(16)
            .items(.{
            Box()
                .layout(.x_between_center)
                .direction(.column)
                .height(.percent(100))
                .border(.right(1, .palette(.border_color_light)))
                .children({
                // Sidebar header
                Box()
                    .width(.percent(100))
                    .layout(.x_between_center)
                    .height(.px(48))
                    .border(.bottom(1, .palette(.border_color_light)))
                    .padding(.horizontal(12))
                    .children({
                    Text("Requests")
                        .font(24, 100, .palette(.text_color)).end();
                    // Add request button
                    ButtonCtx(Sidebar.addTab, .{})
                        .size(.hw(.px(28), .px(28)))
                        .border(.simple(.palette(.text_color)))
                        .pointer()
                        .layout(.center)
                        .children({
                        Icon(.plus)
                            .font(14, 300, .palette(.text_color))
                            .end();
                    });
                });
                // Sidebar content
                Sidebar.render();
            }),
        });

        // ── Main content ──
        if (view == .multi) {
            // Multi view: all requests visible
            Stack()
                .width(.expand)
                .height(.percent(100))
                .scroll(.scroll_y())
                .spacing(48)
                .children({
                for (RequestStore.items(), 0..) |*req, idx| {
                    Panel(req, idx);
                }
            });
        } else {
            // Global view: single request editor + response
            Stack()
                .width(.expand)
                .height(.percent(100))
                .scroll(.none())
                .children({

                // Request tab bar
                Box()
                    .width(.percent(100))
                    .padding(.xy(12, 8))
                    .height(.px(48))
                    .spacing(12)
                    .border(.bottom(1, .palette(.border_color_light)))
                    .children({
                    _ = Tabs.create("request-tabs", Sidebar.tabItems())
                        .default(Sidebar.currentTabDefault())
                        .onClick(Sidebar.reparseRequest)
                        .Trigger(Menu);
                    ButtonCtx(Sidebar.addTab, .{})
                        .size(.hw(.px(28), .px(28)))
                        .border(.simple(.palette(.text_color)))
                        .layout(.center)
                        .children({
                        Icon(.plus)
                            .font(14, 300, .palette(.text_color))
                            .end();
                    });
                });

                // URL bar: [Method] [URL Input] [Send]
                Box()
                    .width(.percent(100))
                    .padding(.xy(16, 8))
                    .spacing(8)
                    .layout(.left_center)
                    .border(.bottom(1, .palette(.border_color_light)))
                    .children({
                    // Method dropdown
                    Box()
                        .width(.px(100))
                        .children({
                        method_select.render();
                    });

                    // URL input
                    Box()
                        .width(.expand)
                        .children({
                        Field.create(.{
                            .label = "URL",
                            .value = .{ .string = RequestStore.currentUrlPtr() },
                            .on_change = onUrlChange,
                            .placeholder = .{ .string = "http://localhost:8080/api/v1/..." },
                        }).Component(UrlFieldComp);
                    });

                    // Send button
                    ButtonCtx(ResponseStore.submitRequest, .{})
                        .height(.px(36))
                        .padding(.xy(16, 0))
                        .background(.palette(.tint))
                        .duration(100)
                        .pointer()
                        .layout(.center)
                        .hover(.{ .background = .hex("#222160"), .text_color = .white })
                        .children({
                        Box()
                            .layout(.left_center)
                            .spacing(6)
                            .children({
                            Icon(.send)
                                .font(14, 300, .palette(.background))
                                .end();
                            Text("Send")
                                .font(14, 300, .palette(.background))
                                .fontFamily("IBM Plex Sans,monospace")
                                .end();
                        });
                    });
                });

                // Request body tabs: Body | Headers
                var req_tab_index: usize = 0;
                Box()
                    .width(.percent(100))
                    .padding(.xy(16, 8))
                    .layout(.x_between_center)
                    .border(.bottom(1, .palette(.border_color_light)))
                    .children({
                    req_tab_index = Tabs.create("request-body-tabs", &.{ "Body", "Headers" })
                        .Trigger(RequestTabButton);
                });

                // Request body content
                switch (req_tab_index) {
                    0 => {
                        // Body editor
                        Box()
                            .width(.percent(100))
                            .height(.percent(40))
                            .children({
                            const editor = RequestStore.currentBodyEditor();
                            editor.on_change = onBodyChange;
                            editor.render();
                        });
                    },
                    1 => {
                        // Headers editor
                        Box()
                            .width(.percent(100))
                            .height(.percent(40))
                            .children({
                            HeadersEditor.render();
                        });
                    },
                    else => {},
                }

                // Response panel
                ResponsePanel();
            });
        }
    });
}

fn RequestTabButton(_: *Tabs, name: []const u8, is_active: bool) void {
    Box()
        .inlineStyle("min-width: 60px;", .{})
        .layout(.center)
        .children({
        Vapor.TextFmt("{{{s}}}", .{Vapor.utils.toLowerCase(name, .frame)})
            .pointer()
            .fontFamily("IBM Plex Sans,monospace")
            .font(14, 300, if (is_active) Theme.text else Theme.text_secondary)
            .end();
    });
}
