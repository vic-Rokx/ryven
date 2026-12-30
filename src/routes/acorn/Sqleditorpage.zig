const std = @import("std");
const Vapor = @import("vapor");
const SQLEditor = @import("SQLEditor.zig");

const Opaque = @import("opaque-ui");
const Button = Opaque.Button;
const Tabs = Opaque.Tabs;
const Icon = Vapor.Icon;
const Box = Vapor.Box;
const Stack = Vapor.Stack;
const Text = Vapor.Text;

const Theme = @import("Overview.zig").Theme;
const QueryStore = @import("QueryStore.zig");
const ResultStore = @import("ResultStore.zig");
const ChartPanel = @import("ChartPanel.zig");
const SchemaPanel = @import("SchemaPanel.zig");
const HistoryPanel = @import("HistoryPanel.zig");
const SqlPanel = @import("SqlPanel.zig");
const Sidebar = @import("Sidebar.zig");

// ── Lifecycle ────────────────────────────────────────────────────────

pub var editor: SQLEditor = undefined;
pub fn init() void {
    Vapor.Page(.{ .route = "/sql_editor" }, render, null);
    const allocator = Vapor.arena(.persist);

    editor = SQLEditor.init();
    editor.on_change = onSqlChange;

    QueryStore.init(allocator);
    Sidebar.init(allocator);
    ResultStore.init(allocator);
    ChartPanel.init(allocator, &ResultStore.rows);
    SchemaPanel.init(allocator);
    HistoryPanel.init(allocator);
    _ = Vapor.addGlobalListener(.keydown, submitOnEnter);
}

/// The schema sidebar's data, fetched when the editor is first shown
/// rather than on every page.
fn mount() void {
    SchemaPanel.fetchSchemas();
}

fn onSqlChange(_: *Vapor.Event) void {
    QueryStore.updateCurrentSql(editor.text);
}

fn submitOnEnter(evt: *Vapor.Event) void {
    if (Vapor.Kit.throttle(16)) return;
    if (std.mem.eql(u8, evt.key(), "Enter") and evt.metaKey()) {
        evt.preventDefault();
        ResultStore.submitSql();
    }
}

// ── Tab Menu ─────────────────────────────────────────────────────────

fn copy() void {
    std.log.info("copy", .{});
}

fn MenuComponent(name: []const u8) void {
    Box()
        .padding(.xy(8, 4))
        .layout(.x_even_center)
        .spacing(4)
        .children({
        Vapor.Button(copy, .{})
            .pointer()
            .size(.squarePx(32))
            .hover(.{ .background = .palette(.tint), .text_color = .palette(.background) })
            .children({
            Icon(.copy)
                .fontSize(14)
                .end();
        });
        Vapor.Button(Sidebar.deleteTab, .{name})
            .size(.squarePx(32))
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
        .border = .thin(.palette(.border_color_light)),
    })
        .Trigger(Sidebar.TriggerComponent, .{ tabs_ptr, name, is_active })
        .Component(MenuComponent, .{name})
        .end();
}

// ── Render ───────────────────────────────────────────────────────────

fn render() void {
    Box()
        .height(.percent(100))
        .width(.percent(100))
        .layout(.x_between)
        .scroll(.none())
        .onMount(mount, .{})
        .children({

        // ── Left sidebar ──
        Sidebar.render();

        // ── Main content ──
        Stack()
            .scroll(.none())
            .width(.percent(80))
            .responsive(.mobile, .{
                .size = .w(.percent(100)),
                .flex_type = if (Sidebar.phone_open) .hidden else null,
            })
            .height(.grow)
            .children({

            // SQL Editor pane
            Stack()
                .width(.percent(100))
                .children({
                Box()
                    .width(.percent(100))
                    .padding(.xy(12, 8))
                    .spacing(12)
                    .responsive(.mobile, .{ .scroll = .scrollX() })
                    .children({
                    // The sidebar, on a phone.
                    Vapor.Button(Sidebar.togglePhone, .{})
                        .showOn(.mobile)
                        .ariaLabel("Queries, history and schemas")
                        .size(.hw(.px(28), .px(28)))
                        .layout(.center)
                        .border(.thin(.palette(.text_color)))
                        .children({
                        Icon(.list_ul)
                            .font(14, 300, Theme.text)
                            .end();
                    });
                    _ = Tabs.create("sql-tabs", Sidebar.tabItems())
                        .default(Sidebar.currentTabDefault())
                        .onClick(Sidebar.reparseSql)
                        .Trigger(Menu);
                    Vapor.Button(Sidebar.addTab, .{})
                        .size(.hw(.px(28), .px(28)))
                        .border(.thin(.palette(.text_color)))
                        .children({
                        Icon(.plus)
                            .font(16, 300, Theme.text)
                            .end();
                    });
                });
                editor.render();
            });

            // Tab bar + submit button
            var tab_index: usize = 0;
            Box()
                .layout(.x_between_center)
                .width(.percent(100))
                .padding(.all(16))
                .responsive(.mobile, .{ .flex_wrap = .wrap, .spacing = 12, .padding = .all(12) })
                .children({
                tab_index = Tabs.NavBar("editor-tabs", &.{
                    "Results",
                    "Chart",
                    "Explain",
                });
                Box()
                    .spacing(16)
                    .children({
                    // Button(Vapor.lib.checkWasmMemory, .{}).children({
                    //     Text("Check Memory")
                    //         .fontSize(16)
                    //         .end();
                    // });
                    Button(ResultStore.submitSql, .{})
                        .background(.transparentize(.palette(.tint), 1))
                        .height(.px(36))
                        .padding(.xy(12, 6))
                        .pointer()
                        .children({
                        Text("Submit ⌘ + Enter")
                            .font(14, 300, .palette(.background))
                            .whiteSpace(.nowrap)
                            .end();
                    });
                    Button(ResultStore.downloadJson, .{})
                        .background(.transparentize(.palette(.tint), 1))
                        .height(.px(36))
                        .width(.px(36))
                        .layout(.center)
                        .padding(.all(0))
                        .pointer()
                        .children({
                        Vapor.Icon(.filetype_json)
                            .fontFamily("Montserrat")
                            .font(14, 300, .palette(.background))
                            .end();
                    });
                });
            });

            // Tab content
            switch (tab_index) {
                0 => renderResultsTab(),
                1 => ChartPanel.render(),
                2 => SqlPanel.render(),
                else => {},
            }

            // Bottom spacer
            Box()
                .width(.percent(100))
                .height(.px(56))
                .children({});
        });
    });
}

fn renderResultsTab() void {
    const has_rows = if (ResultStore.current_req) |req| req.state() == .ok else false;
    Box()
        .width(.percent(100))
        .height(.expand)
        .border(.thin(.palette(.border_color_light)))
        // Rows from the top, and more of them than fit are scrolled to.
        .layout(if (has_rows) .top_left else .center)
        .scroll(.scrollY())
        .children({
        if (ResultStore.current_req) |req| {
            switch (req.state()) {
                .idle => {
                    Vapor.Svg(.{ .svg = @embedFile("loader.svg"), .override = true })
                        .size(.squarePx(36))
                        .end();
                },
                .loading => {
                    Vapor.Svg(.{ .svg = @embedFile("loader.svg"), .override = true })
                        .size(.squarePx(36))
                        .end();
                },
                .err => {
                    if (ResultStore.err_response) |err| {
                        Stack()
                            .spacing(8)
                            .width(.percent(30))
                            .responsive(.mobile, .{ .size = .w(.percent(90)) })
                            .border(.thin(.palette(.text_color)))
                            .padding(.all(8))
                            .children({
                            Vapor.TextFmt("{s} {s}", .{ err.code, err.severity })
                                .font(16, 300, .palette(.text_color))
                                .end();
                            Text(err.message)
                                .font(14, 300, .palette(.text_color))
                                .end();
                        });
                    } else {
                        Stack()
                            .spacing(8)
                            .width(.percent(30))
                            .responsive(.mobile, .{ .size = .w(.percent(90)) })
                            .border(.thin(.palette(.text_color)))
                            .padding(.all(8))
                            .children({
                            Text("Unknown Error")
                                .font(16, 300, .palette(.text_color))
                                .end();
                        });
                    }
                },
                .ok => {
                    ResultStore.renderTable();
                },
            }
        }
    });
}
