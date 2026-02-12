const std = @import("std");
const Vapor = @import("vapor");

const Opaque = @import("../../components/Opaque.zig");
const Button = Opaque.Button;
const Tabs = Opaque.Tabs;
const Chart = Opaque.Chart;
const Icon = Vapor.Icon;
const Box = Vapor.Box;
const Stack = Vapor.Stack;
const Text = Vapor.Text;
const TextFmt = Vapor.TextFmt;

const Theme = @import("../acorn/Overview.zig").Theme;
const ErrorStore = @import("ErrorStore.zig");
const ReplayStore = @import("ReplayStore.zig");
const ErrorListPanel = @import("ErrorListPanel.zig");
const ErrorDetailPanel = @import("ErrorDetailPanel.zig");

// ── Chart Data ──────────────────────────────────────────────────────

var error_rate_chart: Chart = undefined;
const error_rate_points = [_]Chart.Point{
    .{ .x = 1, .y = 5 },   .{ .x = 2, .y = 3 },
    .{ .x = 3, .y = 8 },   .{ .x = 4, .y = 12 },
    .{ .x = 5, .y = 4 },   .{ .x = 6, .y = 15 },
    .{ .x = 7, .y = 47 },  .{ .x = 8, .y = 23 },
    .{ .x = 9, .y = 18 },  .{ .x = 10, .y = 9 },
    .{ .x = 11, .y = 6 },  .{ .x = 12, .y = 14 },
    .{ .x = 13, .y = 7 },  .{ .x = 14, .y = 3 },
    .{ .x = 15, .y = 11 }, .{ .x = 16, .y = 8 },
    .{ .x = 17, .y = 19 }, .{ .x = 18, .y = 25 },
    .{ .x = 19, .y = 10 }, .{ .x = 20, .y = 6 },
    .{ .x = 21, .y = 4 },  .{ .x = 22, .y = 13 },
    .{ .x = 23, .y = 7 },  .{ .x = 24, .y = 9 },
};

// ── View State ──────────────────────────────────────────────────────

var view_mode: ViewMode = .split;

const ViewMode = enum {
    split,
    overview,
};

fn toggleViewMode() void {
    view_mode = if (view_mode == .split) .overview else .split;
}

// ── Lifecycle ───────────────────────────────────────────────────────

pub fn init() void {
    Vapor.Page(.{ .route = "/errors" }, render, null);
    const allocator = Vapor.arena(.persist);

    const width: f32 = Vapor.lib.browser_width;

    ErrorStore.init(allocator);
    ReplayStore.init(allocator);

    error_rate_chart = .init(Vapor.arena(.persist), .{
        .height = 240,
        .width = @as(u32, @intFromFloat(width * 0.8)),
        .margin = .{ .top = 20, .bottom = 0, .left = 0, .right = 0 }, // Defaults
        .palette = .{ .colors = &.{ "#6366f1", "#10b981", "#f59e0b" } },
    });
    error_rate_chart.addSeries(.line, "Error Rate", &error_rate_points, .{ .color = .hex("#ef4444") }) catch unreachable;
    error_rate_chart.build() catch unreachable;
}

// ── Summary Cards ───────────────────────────────────────────────────

const CardKind = enum { unresolved, fatal, events_24h, total };

fn SummaryCard(kind: CardKind) void {
    const label_text = switch (kind) {
        .unresolved => "Unresolved",
        .fatal => "Fatal",
        .events_24h => "Last 24h",
        .total => "Total Events",
    };
    const value = switch (kind) {
        .unresolved => ErrorStore.unresolvedCount(),
        .fatal => ErrorStore.fatalCount(),
        .events_24h => ErrorStore.errorsInLast24h(),
        .total => ErrorStore.totalOccurrences(),
    };
    const icon_token: *const Vapor.IconTokens = switch (kind) {
        .unresolved => .bug,
        .fatal => .exclamation_triangle,
        .events_24h => .clock,
        .total => .graph_up,
    };
    const accent = switch (kind) {
        .unresolved => Vapor.Types.Color.hex("#ef4444"),
        .fatal => Vapor.Types.Color.hex("#dc2626"),
        .events_24h => Vapor.Types.Color.hex("#f59e0b"),
        .total => Vapor.Types.Color.hex("#3b82f6"),
    };

    Box()
        .width(.expand)
        .border(.simple(.palette(.border_color_light)))
        .padding(.all(16))
        .spacing(8)
        .children({
        Box()
            .width(.percent(100))
            .layout(.x_between_center)
            .children({
            Text(label_text)
                .font(12, 300, .palette(.text_color))
                .fontFamily("IBM Plex Mono,monospace")
                .end();
            Vapor.Icon(icon_token)
                .font(16, 300, accent)
                .end();
        });
        TextFmt("{d}", .{value})
            .font(28, 300, accent)
            .fontFamily("IBM Plex Mono,monospace")
            .end();
    });
}

// ── Overview Mode (stats + chart) ───────────────────────────────────

fn renderOverview() void {
    Stack()
        .width(.percent(100))
        .spacing(24)
        .padding(.all(24))
        .children({

        // Summary cards
        Box()
            .width(.percent(100))
            .spacing(16)
            .children({
            SummaryCard(.unresolved);
            SummaryCard(.fatal);
            SummaryCard(.events_24h);
            SummaryCard(.total);
        });

        // Error rate chart
        Stack()
            .width(.percent(100))
            .spacing(8)
            .children({
            Text("Error Rate (24h)")
                .font(16, 300, .palette(.text_color))
                .end();
            error_rate_chart.render();
        });
    });
}

// ── Main Render ─────────────────────────────────────────────────────

fn render() void {
    Box()
        .width(.percent(100))
        .height(.percent(100))
        .scroll(.none())
        .children({
        if (view_mode == .overview) {
            Stack()
                .width(.percent(100))
                .height(.percent(100))
                .scroll(.scroll_y())
                .children({

                // Top bar
                Box()
                    .width(.percent(100))
                    .layout(.x_between_center)
                    .padding(.xy(16, 8))
                    .height(.px(48))
                    .border(.bottom(1, .palette(.border_color_light)))
                    .children({
                    Box()
                        .layout(.left_center)
                        .spacing(8)
                        .children({
                        Icon(.bug)
                            .font(20, 300, .palette(.text_color))
                            .end();
                        Text("Error Dashboard")
                            .font(20, 200, .palette(.text_color))
                            .end();
                    });
                    Vapor.ButtonCtx(toggleViewMode, .{})
                        .padding(.xy(8, 4))
                        .pointer()
                        .border(.simple(.palette(.border_color_light)))
                        .textColor(.palette(.text_color))
                        .hover(.{ .background = .palette(.tint), .text_color = .palette(.background) })
                        .children({
                        Text("Issue View")
                            .font(12, 300, null)
                            .fontFamily("IBM Plex Mono,monospace")
                            .end();
                    });
                });

                renderOverview();
            });
        } else {
            // Split view: error list + detail
            Stack()
                .width(.percent(100))
                .height(.percent(100))
                .children({

                // Top bar
                Box()
                    .width(.percent(100))
                    .layout(.x_between_center)
                    .padding(.xy(16, 8))
                    .height(.px(48))
                    .border(.bottom(1, .palette(.border_color_light)))
                    .children({
                    Box()
                        .layout(.left_center)
                        .spacing(8)
                        .children({
                        Text("Traces and Errors")
                            .font(20, 200, .palette(.text_color))
                            .end();
                    });
                    Box()
                        .spacing(8)
                        .children({
                        Vapor.ButtonCtx(toggleViewMode, .{})
                            .padding(.xy(8, 4))
                            .pointer()
                            .border(.simple(.palette(.border_color_light)))
                            .textColor(.palette(.text_color))
                            .hover(.{ .background = .palette(.tint), .text_color = .palette(.background) })
                            .children({
                            Text("Overview")
                                .font(12, 300, null)
                                .fontFamily("IBM Plex Mono,monospace")
                                .end();
                        });
                    });
                });

                // Split panels
                Box()
                    .width(.percent(100))
                    .height(.expand)
                    .layout(.x_between)
                    .scroll(.none())
                    .children({
                    ErrorListPanel.render();
                    // ErrorDetailPanel.render();
                });
            });
        }
    });
}
