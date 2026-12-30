const std = @import("std");
const Vapor = @import("vapor");

const Opaque = @import("opaque-ui");
const DynamicRow = Opaque.DynamicRow;
const Chart = Opaque.Chart;
const Value = Opaque.Value;
const Select = Opaque.Select;
const Text = Vapor.Text;
const Stack = Vapor.Stack;
const Row = Vapor.Row;

// ── Constants ────────────────────────────────────────────────────────

/// More bars than this are thinner than a pixel, and slow to draw.
const max_bars: usize = 500;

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

// ── State ────────────────────────────────────────────────────────────

var chart: Chart = undefined;
var select_x_axis: Select([]const u8) = undefined;
var select_y_axis: Select([]const u8) = undefined;

/// The names of the picked columns, kept here as the results' own go with the
/// next query.
var x_column: ColumnName = .{};
var y_column: ColumnName = .{};

/// The drawn points and their labels, until the next draw.
var drawn: std.heap.ArenaAllocator = undefined;
var labels: []const []const u8 = &.{};

/// Shared reference to result rows (owned by ResultStore).
var rows_ref: *Vapor.Array(DynamicRow) = undefined;

const ColumnName = struct {
    // Postgres cuts names at 63 bytes.
    buf: [64]u8 = undefined,
    len: usize = 0,

    fn set(self: *ColumnName, name: []const u8) void {
        self.len = if (name.len <= self.buf.len) name.len else 0;
        @memcpy(self.buf[0..self.len], name[0..self.len]);
    }

    fn get(self: *const ColumnName) ?[]const u8 {
        return if (self.len == 0) null else self.buf[0..self.len];
    }
};

// ── Lifecycle ────────────────────────────────────────────────────────

pub fn init(allocator: std.mem.Allocator, rows_ptr: *Vapor.Array(DynamicRow)) void {
    rows_ref = rows_ptr;
    drawn = .init(allocator);

    select_x_axis = .fromItems(&.{});
    select_y_axis = .fromItems(&.{});
    select_x_axis.on_select = onSelectX;
    select_y_axis.on_select = onSelectY;

    const browser_width = Vapor.lib.browser_width;
    chart = Chart.init(allocator, .{
        .height = 300,
        .width = @intFromFloat(browser_width * 0.8 * 0.8),
    });
    chart.xAxis(.{ .formatter = rowLabel, .show_axis_line = false, .color = .palette(.border_color_light) });
    chart.yAxis(.{ .show_axis_line = false, .scale = .{ .domain = .auto_zero, .padding = 0 } });
    chart.addSeries(.bar, "Results", &.{}, series_options) catch unreachable;
    draw();
}

// ── Public API ───────────────────────────────────────────────────────

/// New results are in: their columns can be picked, and those picked before
/// stay so when the results have them too.
pub fn resetColumns(column_items: []Select([]const u8).Item) void {
    resetSelect(&select_x_axis, &x_column, column_items);
    resetSelect(&select_y_axis, &y_column, column_items);
    draw();
}

fn resetSelect(select: *Select([]const u8), column: *ColumnName, column_items: []Select([]const u8).Item) void {
    select.resetColumns(column_items);
    // Its label went with the results before.
    select._selected_item = null;
    if (column.get()) |name| {
        for (column_items) |item| {
            if (std.mem.eql(u8, item.value, name)) return select.default(item);
        }
    }
    column.set("");
}

// ── The bars ─────────────────────────────────────────────────────────

/// A bar per row, as high as its value in the Y column. A row without a number
/// there leaves its place empty.
fn draw() void {
    _ = drawn.reset(.retain_capacity);
    const arena = drawn.allocator();
    labels = &.{};
    var points = Vapor.Array(Chart.Point).init(arena);

    const rows = rows_ref.items[0..@min(rows_ref.items.len, max_bars)];
    if (y_column.get()) |y_name| {
        const names = arena.alloc([]const u8, rows.len) catch return;
        for (rows, names, 0..) |row, *name, i| {
            name.* = labelOf(arena, row, i);
            const y = numberOf(row.get(y_name) orelse continue) orelse continue;
            points.append(.{ .x = @floatFromInt(i), .y = y }) catch return;
        }
        labels = names;
    }

    chart.config.empty_text = if (rows_ref.items.len == 0)
        "Run a query to chart its rows"
    else if (y_column.get() == null)
        "Choose a Y axis"
    else
        "No numbers in this column";
    chart.updateSeries(&.{.{ .data = points.items, .name = "Results" }});
}

/// The number in a cell. Postgres' numeric comes as text.
fn numberOf(value: Value) ?f64 {
    const number: f64 = switch (value) {
        .int => |v| @floatFromInt(v orelse return null),
        .float => |v| v orelse return null,
        .string => |v| std.fmt.parseFloat(f64, v orelse return null) catch return null,
        else => return null,
    };
    return if (std.math.isFinite(number)) number else null;
}

/// What the row has in the X column; without one, its number.
fn labelOf(arena: std.mem.Allocator, row: DynamicRow, index: usize) []const u8 {
    const value = row.get(x_column.get() orelse "") orelse
        return std.fmt.allocPrint(arena, "{d}", .{index + 1}) catch "";
    return shortLabel(arena, value.toString()) catch "";
}

/// The label's first line, at most 16 letters of it. The chart puts it in its
/// SVG as it is, so what would be markup there becomes a sign that looks alike.
fn shortLabel(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    var short = Vapor.Array(u8).init(arena);
    const view = std.unicode.Utf8View.init(text) catch return "";
    var letters = view.iterator();
    var count: usize = 0;
    while (letters.nextCodepointSlice()) |letter| : (count += 1) {
        if (letter[0] == '\n') break;
        if (count == 16) {
            try short.appendSlice("…");
            break;
        }
        try short.appendSlice(switch (letter[0]) {
            '<' => "‹",
            '>' => "›",
            '&' => "＆",
            else => letter,
        });
    }
    return short.items;
}

/// The label under a bar and at the top of its tooltip. Nothing between bars.
fn rowLabel(x: f64, _: []u8) []const u8 {
    if (x < 0 or x != @trunc(x) or x >= @as(f64, @floatFromInt(labels.len))) return "";
    return labels[@intFromFloat(x)];
}

// ── Select Callbacks ─────────────────────────────────────────────────

// Picking the picked one again takes the choice back.
fn onSelectY(_: *Select([]const u8), item: *Select([]const u8).Item) void {
    y_column.set(if (item.is_selected) item.value else "");
    draw();
}

fn onSelectX(_: *Select([]const u8), item: *Select([]const u8).Item) void {
    x_column.set(if (item.is_selected) item.value else "");
    draw();
}

/// The chart is as high as its panel, though never too low to read.
fn fitHeight(panel: Vapor.Kit.ResizeEntry) void {
    if (panel.content_height < 1) return;
    const height: u32 = @intFromFloat(@max(160, panel.content_height));
    if (height == chart.config.height) return;
    chart.config.height = height;
    const margin = chart.config.margin;
    chart.bounds.height = @floatFromInt(height - margin.top - margin.bottom);
    draw();
    Vapor.cycle();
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
            // The chart fills this; what a low window leaves no room for is
            // scrolled to.
            .scroll(.scrollY())
            .onResize(fitHeight, .{})
            .border(.thin(.palette(.border_color_light)))
            .children({
            Row()
                .width(.percent(100))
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
            if (rows_ref.items.len > max_bars) {
                Vapor.TextFmt("The first {d} of {d} rows", .{ max_bars, rows_ref.items.len })
                    .font(12, 300, .palette(.text_color))
                    .end();
            }
        });
    });
}
