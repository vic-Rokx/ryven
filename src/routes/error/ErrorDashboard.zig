//! `/errors`: the crashes a vapor app reports into reverb-errors' tables,
//! grouped. Above, the counts (unresolved, fatal, regressed, the last 24
//! hours, all events) and the last 24 hours hour by hour; below, the
//! groups and the selected one's stack, request and the events before it.
//! Fetched each time the page opens, and on Refresh.
const std = @import("std");
const Vapor = @import("vapor");

const Icon = Vapor.Icon;
const Box = Vapor.Box;
const Row = Vapor.Row;
const Stack = Vapor.Stack;
const Text = Vapor.Text;

const Overview = @import("../acorn/Overview.zig");
const Theme = Overview.Theme;
const ErrorStore = @import("ErrorStore.zig");
const ReplayStore = @import("ReplayStore.zig");
const ErrorListPanel = @import("ErrorListPanel.zig");
const ErrorDetailPanel = @import("ErrorDetailPanel.zig");
const mono = "IBM Plex Mono,monospace";

/// On opening the page, and from its Refresh button.
fn refreshData() void {
    ErrorStore.fetchErrorGroups();
    ErrorStore.fetchTimeSeries();
}

pub fn init() void {
    Vapor.Page(.{ .route = "/errors" }, render, null);
    const allocator = Vapor.arena(.persist);
    ErrorStore.init(allocator);
    ReplayStore.init(allocator);
}

fn render() void {
    Stack()
        .onMount(refreshData, .{})
        .width(.percent(100))
        .height(.percent(100))
        .scroll(.none())
        .children({
        Stack()
            .width(.percent(100))
            .spacing(16)
            .padding(.{ .top = 20, .left = 20, .right = 20, .bottom = 16 })
            .responsive(.mobile, .{ .padding = .all(12) })
            .border(.bottom(1, .palette(.border_color_light)))
            .children({
            Row()
                .width(.percent(100))
                .layout(.x_between_center)
                .wrap(.wrap)
                .spacing(16)
                .children({
                Stack()
                    .spacing(8)
                    .children({
                    Overview.Heading("Traces and Errors");
                    Text("The crashes your app reports into your database, grouped, with the events that led up to each.")
                        .font(14, 300, Theme.text_muted)
                        .end();
                });
                Vapor.Button(refreshData, .{})
                    .ariaLabel("Refresh")
                    .layout(.center)
                    .spacing(8)
                    .padding(.xy(14, 8))
                    .pointer()
                    .background(.transparent)
                    .border(.thin(.palette(.text_color)))
                    .textColor(.palette(.text_color))
                    .hover(.{ .background = .palette(.text_color), .text_color = .palette(.background) })
                    .children({
                    Icon(.arrow_clockwise).font(14, 400, null).end();
                    Text("Refresh").font(14, 300, null).end();
                });
            });
            Summary();
        });

        // The groups, and the one picked.
        Box()
            .width(.percent(100))
            .height(.expand)
            .layout(.x_between)
            .scroll(.none())
            .children({
            ErrorListPanel.render();
            ErrorDetailPanel.render();
        });
    });
}

/// The counts, and the last 24 hours beside them.
fn Summary() void {
    Row()
        .width(.percent(100))
        .layout(.left_center)
        .wrap(.wrap)
        .spacing(28)
        .responsive(.mobile, .{ .spacing = 16 })
        .children({
        Count("Unresolved", ErrorStore.unresolvedCount(), ErrorStore.unresolvedCount() > 0);
        Count("Fatal", ErrorStore.fatalCount(), ErrorStore.fatalCount() > 0);
        Count("Regressed", ErrorStore.regressedCount(), ErrorStore.regressedCount() > 0);
        Count("Last 24 hours", ErrorStore.errorsInLast24h(), false);
        Count("All events", ErrorStore.totalOccurrences(), false);
        Trend();
    });
}

fn Count(label: []const u8, value: u32, loud: bool) void {
    Stack()
        .spacing(2)
        .children({
        Text(label).font(12, 300, Theme.text_muted).end();
        Text(Vapor.fmtln("{d}", .{value}))
            .fontFamily(mono)
            .font(22, 300, if (loud) .palette(.danger) else .palette(.text_color))
            .end();
    });
}

/// The last 24 hours, an hour to a bar: all errors, and the fatal part of
/// them in red at the foot.
fn Trend() void {
    const counts = ErrorStore.getTimeSeriesPoints();
    const fatal = ErrorStore.getTimeSeriesFatalPoints();
    var top: f64 = 1;
    for (counts) |p| top = @max(top, p.y);
    Stack()
        .spacing(4)
        .inlineStyle("flex: 1 1 240px; min-width: 200px;", .{})
        .children({
        Text("Hour by hour, the last 24").font(12, 300, Theme.text_muted).end();
        Row()
            .width(.percent(100))
            .height(.px(32))
            .layout(.bottom_left)
            .spacing(2)
            .attribute("role", "img")
            .ariaLabel(Vapor.fmtln("{d} errors in the last 24 hours", .{ErrorStore.errorsInLast24h()}))
            .children({
            for (counts, 0..) |p, i| {
                const all = p.y / top * 100;
                const worst = if (i < fatal.len) fatal[i].y else 0;
                Stack()
                    .height(.percent(100))
                    .layout(.bottom_center)
                    .inlineStyle("flex: 1 1 0; min-width: 0;", .{})
                    .children({
                    Stack()
                        .width(.percent(100))
                        .layout(.bottom_center)
                        .background(.transparentize(.palette(.text_color), 0.6))
                        .inlineStyle("height: {d:.0}%; min-height: 2px;", .{all})
                        .children({
                        if (worst > 0) Box()
                            .width(.percent(100))
                            .background(.palette(.danger))
                            .inlineStyle("height: {d:.0}%;", .{worst / @max(p.y, 1) * 100})
                            .end();
                    });
                });
            }
        });
    });
}
