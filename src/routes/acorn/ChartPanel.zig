const std = @import("std");
const Vapor = @import("vapor");

const Opaque = @import("opaque-ui");
const DynamicRow = Opaque.DynamicRow;
const Chart = Opaque.Chart;
const Select = Opaque.Select;
const Text = Vapor.Text;
const Stack = Vapor.Stack;
const Row = Vapor.Row;

// ── Constants ────────────────────────────────────────────────────────

const AXIS_POINT_COUNT: usize = 100;

// As the overview's bars: black in the light theme, orange in the dark, and
// the other under the pointer.
const chart_color: Vapor.Types.Color = .transparentize(.palette(.chart_1), 0.85);
const shadow_color: Vapor.Types.Color = .transparentize(.palette(.chart_1), 0.5);
const hovered_color: Vapor.Types.Color = .palette(.chart_2);

const series_options = Chart.SeriesOptions{
    .color = chart_color,
    .show_shadow = true,
    .shadow_color = shadow_color,
    .hovered_color = hovered_color,
};

const empty_points: [AXIS_POINT_COUNT]Chart.Point = blk: {
    var pts: [AXIS_POINT_COUNT]Chart.Point = undefined;
    for (&pts, 0..) |*p, i| {
        p.* = .{ .x = @floatFromInt(i + 1), .y = 0 };
    }
    break :blk pts;
};

// ── State ────────────────────────────────────────────────────────────

var chart: Chart = undefined;
var points_array: Vapor.Array(Chart.Point) = undefined;
var select_x_axis: Select([]const u8) = undefined;
var select_y_axis: Select([]const u8) = undefined;

/// Shared reference to result rows (owned by ResultStore).
var rows_ref: *Vapor.Array(DynamicRow) = undefined;

// ── Lifecycle ────────────────────────────────────────────────────────

pub fn init(allocator: std.mem.Allocator, rows_ptr: *Vapor.Array(DynamicRow)) void {
    rows_ref = rows_ptr;
    points_array = Vapor.Array(Chart.Point).init(allocator);

    select_x_axis = .fromItems(&.{});
    select_y_axis = .fromItems(&.{});
    select_x_axis.on_select = onSelectX;
    select_y_axis.on_select = onSelectY;

    const browser_width = Vapor.lib.browser_width;
    chart = Chart.init(allocator, .{
        .height = 300,
        .width = @intFromFloat(browser_width * 0.8 * 0.8),
    });
    chart.addSeries(.bar, "Results", empty_points[0..], series_options) catch unreachable;
    chart.build() catch unreachable;
}

// ── Public API ───────────────────────────────────────────────────────

pub fn resetColumns(column_items: []Select([]const u8).Item) void {
    select_x_axis.resetColumns(column_items);
    select_y_axis.resetColumns(column_items);
}

// ── Chart Point Distribution ─────────────────────────────────────────

fn distributedX(row_index: usize, row_count: usize) f64 {
    if (row_count == 1) return @as(f64, @floatFromInt(AXIS_POINT_COUNT)) / 2.0;
    const span: f64 = @floatFromInt(AXIS_POINT_COUNT - 1);
    const t: f64 = @as(f64, @floatFromInt(row_index)) / @as(f64, @floatFromInt(row_count - 1));
    return 1.0 + t * span;
}

fn extractNumericY(value: anytype) f64 {
    return switch (value) {
        .int => |v| @floatFromInt(v.?),
        .float => |v| v.?,
        else => 0,
    };
}

fn buildDistributedPoints(column_name: []const u8) void {
    points_array.clearRetainingCapacity();

    const rows = rows_ref.items;
    if (rows.len == 0) {
        points_array.appendSlice(empty_points[0..]) catch unreachable;
        return;
    }

    var data_points: [AXIS_POINT_COUNT]Chart.Point = empty_points;

    for (rows, 0..) |row, i| {
        const value = row.get(column_name) orelse return;
        const x = distributedX(i, rows.len);
        const y = extractNumericY(value);
        const slot = @min(
            AXIS_POINT_COUNT - 1,
            @as(usize, @intFromFloat(@round(x - 1.0))),
        );
        data_points[slot] = .{ .x = @floatFromInt(slot + 1), .y = y };
    }

    points_array.appendSlice(data_points[0..]) catch unreachable;
}

// ── Select Callbacks ─────────────────────────────────────────────────

fn onSelectY(_: *Select([]const u8), item: *Select([]const u8).Item) void {
    buildDistributedPoints(item.value);
    chart.updateSeries(&.{.{ .data = points_array.items, .name = "Results" }});
}

fn onSelectX(_: *Select([]const u8), item: *Select([]const u8).Item) void {
    points_array.clearRetainingCapacity();
    for (rows_ref.items) |row| {
        const value = row.get(item.value) orelse return;
        switch (value) {
            .int => |v| points_array.append(.{ .x = 1, .y = @floatFromInt(v.?) }) catch unreachable,
            .float => |v| points_array.append(.{ .x = 1, .y = v.? }) catch unreachable,
            else => continue,
        }
    }
}

// ── Render ───────────────────────────────────────────────────────────

pub fn render() void {
    Row()
        .width(.percent(100))
        .height(.grow)
        .children({
        Row()
            .width(.percent(80))
            .height(.grow)
            // The chart keeps its size; the rest of it is scrolled to.
            .scroll(.{ .x = .scroll, .y = .scroll })
            .border(.thin(.palette(.border_color_light)))
            .children({
            Row()
                .width(.px(@floatFromInt(chart.config.width)))
                .height(.grow)
                .children({
                chart.render();
            });
        });
        Stack()
            .width(.percent(20))
            .height(.grow)
            .border(.sharp(.{ .top = 1, .bottom = 1, .right = 1 }, .palette(.border_color_light)))
            .layout(.top_left)
            .spacing(8)
            .padding(.all(8))
            .children({
            Text("Chart Options")
                .font(14, 300, .palette(.text_color))
                .end();
            Stack()
                .width(.percent(100))
                .spacing(8)
                .children({
                Text("X Axis")
                    .font(14, 300, .palette(.text_color))
                    .end();
                select_x_axis.render();
            });
            Stack()
                .width(.percent(100))
                .spacing(8)
                .children({
                Text("Y Axis")
                    .font(14, 300, .palette(.text_color))
                    .end();
                select_y_axis.render();
            });
        });
    });
}
