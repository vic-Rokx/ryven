const std = @import("std");
const Vapor = @import("vapor");
const backend = @import("../backend.zig");

const Opaque = @import("opaque-ui");
const DynamicRow = Opaque.DynamicRow;
const Chart = Opaque.Chart;
const Select = Opaque.Select;
const Text = Vapor.Text;
const Stack = Vapor.Stack;
const Box = Vapor.Box;
const SQLEditor = @import("Sqleditorpage.zig");
const Button = Opaque.Button;
const HistoryPanel = @import("HistoryPanel.zig");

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
pub var requesting: bool = false;

pub const ErrResponse = struct {
    code: []const u8,
    severity: []const u8,
    message: []const u8,
    position: ?[]const u8 = null,
    table: ?[]const u8 = null,
    schema: ?[]const u8 = null,
    constraint: ?[]const u8 = null,
    detail: ?[]const u8 = null,
};

pub var err_response: ?ErrResponse = null;

// ── Lifecycle ────────────────────────────────────────────────────────

pub fn init() void {}

// ── Submit ───────────────────────────────────────────────────────────

const fetch = Vapor.fetch;

// For EXPLAIN ANALYZE
var explain: ?ExplainResponse = null;
const ExplainResponse = struct {
    lines: []const []const u8,
};

const Json = Vapor.Kit.Json;
pub fn submitSql() void {
    err_response = null;
    requesting = true;
    // The backend adds EXPLAIN (ANALYZE) and rolls the statement back.
    fetch(backend.url("/sql_explain"), .{
        .method = .POST,
        .use_credentials = true,
        .body = SQLEditor.editor.text,
    }).handle(handleResponse, .{});
}

fn handleResponse(response: Vapor.Fetch.Result) void {
    switch (response) {
        .ok => |resp| handleSuccess(resp),
        .err => |resp| handleError(resp),
    }
    requesting = false;
}

fn handleSuccess(resp: Vapor.Fetch.Response) void {
    explain = Json.parse(ExplainResponse, resp.body, .view) catch |err| {
        std.log.err("Failed to parse result: {any} {s}", .{ err, resp.body });
        return;
    };
}

fn handleError(resp: Vapor.Fetch.ErrorResponse) void {
    err_response = Json.parse(ErrResponse, resp.body, .view) catch |err| {
        std.log.err("Failed to parse error response: {any}", .{err});
        return;
    };
}

// ── Render ───────────────────────────────────────────────────────────

pub fn render() void {
    Box()
        .width(.percent(100))
        .height(.grow)
        .border(.thin(.palette(.border_color_light)))
        .children({
        Stack()
            .width(.percent(100))
            .height(.grow)
            .layout(.center)
            .children({
            Box()
                .border(.bottom(1, .palette(.border_color_light)))
                .width(.percent(100))
                .padding(.xy(12, 8))
                .layout(.x_between_center)
                .children({
                Text("Run Diagnostic")
                    .font(16, 300, .palette(.text_color))
                    .end();

                Vapor.Button(submitSql, .{})
                    .height(.px(36))
                    .padding(.xy(12, 6))
                    .border(.thin(.palette(.text_color)))
                    .pointer()
                    .children({
                    Text("Explain + Analyze")
                        .fontFamily("Montserrat")
                        .font(14, 300, .palette(.text_color))
                        .end();
                });
            });

            Stack()
                .width(.percent(100))
                .height(.grow)
                .scroll(.scrollY())
                .padding(.vertical(16))
                .children({
                if (err_response) |err| {
                    Stack()
                        .spacing(8)
                        .padding(.all(8))
                        .children({
                        Vapor.TextFmt("{s} {s}", .{ err.code, err.severity })
                            .font(16, 300, .palette(.text_color))
                            .end();
                        Text(err.message)
                            .font(14, 300, .palette(.text_color))
                            .end();
                    });
                } else if (explain) |e| {
                    Stack()
                        .spacing(8)
                        .padding(.all(8))
                        .children({
                        for (e.lines) |line| {
                            Text(line)
                                .font(16, 300, .palette(.text_color))
                                .end();
                        }
                    });
                }
            });
        });
    });
}
