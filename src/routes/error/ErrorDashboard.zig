const std = @import("std");
const Vapor = @import("vapor");

const Opaque = @import("opaque-ui");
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

// ── Chart ──────────────────────────────────────────────────────────

var error_rate_chart: Chart = undefined;
/// The `ErrorStore.timeseries_generation` the chart was drawn from.
var chart_generation: u32 = 0;

// ── View State ─────────────────────────────────────────────────────

var view_mode: ViewMode = .split;

const ViewMode = enum { split, overview };

fn toggleViewMode() void {
    view_mode = if (view_mode == .split) .overview else .split;
    Vapor.lib.store("view_mode", view_mode);
}

/// On opening the page, and from its Refresh buttons.
fn refreshData() void {
    ErrorStore.fetchErrorGroups();
    ErrorStore.fetchTimeSeries();
}

// ── Lifecycle ──────────────────────────────────────────────────────

pub fn init() void {
    Vapor.Page(.{ .route = "/errors" }, render, null);
    const allocator = Vapor.arena(.persist);

    const width: f32 = Vapor.lib.browser_width;

    ErrorStore.init(allocator);
    ReplayStore.init(allocator);

    error_rate_chart = .init(Vapor.arena(.persist), .{
        .height = 240,
        .width = @as(u32, @intFromFloat(width * 0.8)),
        .palette = .{ .colors = &.{ "#ef4444", "#6b7280" } },
        .show_line = true,
    });

    view_mode = Vapor.lib.getStore(ViewMode, "view_mode") orelse .split;
}

/// Rebuild chart with latest timeseries data. Called from render when data arrives.
fn rebuildChart() void {
    if (!ErrorStore.timeseries_loaded) return;
    if (chart_generation == ErrorStore.timeseries_generation) return;

    const points = ErrorStore.getTimeSeriesPoints();
    const fatal_points = ErrorStore.getTimeSeriesFatalPoints();
    const width: f32 = Vapor.lib.browser_width;

    // Re-init the chart with real data (Chart doesn't have clearSeries,
    // so we re-create it — this only runs once when timeseries loads)
    error_rate_chart = .init(Vapor.arena(.persist), .{
        .height = 240,
        .width = @as(u32, @intFromFloat(width * 0.8)),
        .palette = .{ .colors = &.{ "#ef4444", "#6b7280" } },
        .show_line = true,
    });
    error_rate_chart.addSeries(.line_smooth, "Errors", points, .{
        .color = .palette(.danger),
        .show_dots = false,
    }) catch unreachable;
    error_rate_chart.addSeries(.line_smooth, "Fatal", fatal_points, .{
        .color = .palette(.text_color),
        .show_dots = false,
    }) catch unreachable;
    error_rate_chart.xAxis(.{ .label = "Hour", .tick_count = @intCast(points.len) });
    error_rate_chart.yAxis(.{ .label = "Errors", .tick_count = 5 });
    error_rate_chart.build() catch unreachable;
    chart_generation = ErrorStore.timeseries_generation;
}

// ── Summary Cards ──────────────────────────────────────────────────

const CardKind = enum { unresolved, fatal, events_24h, regressed, total };

fn SummaryCard(kind: CardKind) void {
    const label_text = switch (kind) {
        .unresolved => "Unresolved",
        .fatal => "Fatal",
        .events_24h => "Last 24h",
        .regressed => "Regressed",
        .total => "Total Events",
    };
    const value = switch (kind) {
        .unresolved => ErrorStore.unresolvedCount(),
        .fatal => ErrorStore.fatalCount(),
        .events_24h => ErrorStore.errorsInLast24h(),
        .regressed => ErrorStore.regressedCount(),
        .total => ErrorStore.totalOccurrences(),
    };

    Box()
        .background(.palette(.background))
        .width(.expand)
        .border(.thin(.palette(.border_color_light)))
        .padding(.all(8))
        .spacing(8)
        .children({
        Box()
            .width(.expand)
            .layout(.x_between_center)
            .children({
            Text(label_text)
                .font(18, 300, .palette(.text_color))
                .end();
        });
        TextFmt("{d}", .{value})
            .fontSize(28)
            .end();
    });
}

// ── Overview Mode ──────────────────────────────────────────────────

fn renderOverview() void {
    // Rebuild chart if timeseries arrived
    rebuildChart();

    Stack()
        .width(.percent(100))
        .layer(.dot(0.5, 12, .transparentize(.palette(.border_color), 0.3)))
        .height(.expand)
        .spacing(24)
        .padding(.all(24))
        .children({

        // Summary cards — now includes regressed
        Box()
            .width(.percent(100))
            .spacing(16)
            .children({
            SummaryCard(.unresolved);
            SummaryCard(.fatal);
            SummaryCard(.regressed);
            SummaryCard(.events_24h);
            SummaryCard(.total);
        });

        // Error rate chart — real data
        Stack()
            .width(.percent(100))
            .spacing(8)
            .background(.palette(.background))
            .layout(.center)
            .children({
            Text("Error Rate (24h)")
                .font(16, 300, .palette(.text_color))
                .end();
            if (ErrorStore.timeseries_loaded) {
                error_rate_chart.render();
            } else {
                Text("Loading chart data...")
                    .font(14, 300, .palette(.text_color))
                    .end();
            }
        });
    });
}

// ── Main Render ────────────────────────────────────────────────────

fn render() void {
    Box()
        .onMount(refreshData, .{})
        .width(.percent(100))
        .height(.percent(100))
        .scroll(.none())
        .children({
        if (view_mode == .overview) {
            Stack()
                .width(.percent(100))
                .height(.percent(100))
                .scroll(.scrollY())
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
                        Text("Error Dashboard")
                            .font(20, 200, .palette(.text_color))
                            .end();
                    });
                    Box()
                        .spacing(8)
                        .children({
                        Vapor.Button(refreshData, .{})
                            .height(.px(36))
                            .padding(.xy(16, 0))
                            .border(.thin(.palette(.border_color_light)))
                            .pointer()
                            .layout(.center)
                            .hover(.{ .background = .palette(.tint), .text_color = .palette(.background) })
                            .children({
                            Box()
                                .layout(.left_center)
                                .spacing(6)
                                .children({
                                Icon(.arrow_repeat)
                                    .font(14, 300, .palette(.text_color))
                                    .end();
                                Text("Refresh")
                                    .font(14, 300, .palette(.text_color))
                                    .fontFamily("IBM Plex Sans,monospace")
                                    .end();
                            });
                        });
                        Vapor.Button(toggleViewMode, .{})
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
                                Text("Issue View")
                                    .font(14, 300, .palette(.background))
                                    .fontFamily("IBM Plex Sans,monospace")
                                    .end();
                            });
                        });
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
                    .padding(.xy(8, 8))
                    .height(.px(48))
                    .border(.bottom(1, .palette(.border_color_light)))
                    .children({
                    Box()
                        .layout(.left_center)
                        .spacing(8)
                        .children({
                        Text("Traces and Errors")
                            .font(24, 200, .palette(.text_color))
                            .end();
                    });
                    Box()
                        .spacing(8)
                        .children({
                        Vapor.Button(refreshData, .{})
                            .height(.px(36))
                            .padding(.xy(16, 0))
                            .border(.thin(.palette(.border_color_light)))
                            .pointer()
                            .layout(.center)
                            .hover(.{ .background = .palette(.tint), .text_color = .palette(.background) })
                            .children({
                            Icon(.arrow_repeat)
                                .font(14, 300, .palette(.text_color))
                                .end();
                        });
                        Vapor.Button(toggleViewMode, .{})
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
                                Icon(.stack)
                                    .font(14, 300, .palette(.background))
                                    .end();
                                Text("Overview")
                                    .font(14, 300, .palette(.background))
                                    .fontFamily("IBM Plex Sans,monospace")
                                    .end();
                            });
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
                    ErrorDetailPanel.render();
                });
            });
        }
    });
}
