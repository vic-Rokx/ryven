//! `/`: the database at a glance, from Postgres's own statistics
//! (`GET /stats/*`). Its name and vitals up top, the last hour, day or week of its
//! activity in charts (`/stats/history`, which the backend samples), the
//! sessions running now, where the time goes and each table's upkeep.
//! It refreshes every few seconds while open.
const std = @import("std");
const Vapor = @import("vapor");
const Text = Vapor.Text;
const Box = Vapor.Box;
const Row = Vapor.Row;
const Stack = Vapor.Stack;
const Icon = Vapor.Icon;
const ButtonCtx = Vapor.Button;
const Opaque = @import("opaque-ui");
const Chart = Opaque.Chart;
const Tooltip = Opaque.Tooltip;
const Toast = Opaque.Toast;
const Shell = @import("Shell.zig");
const backend = @import("../backend.zig");
const Queries = @import("Queries.zig");

pub const Theme = Shell.Theme;

const refresh_ms = 5000;
const mono = "IBM Plex Mono,monospace";
/// Where the name given to a project is kept, in this browser: one for
/// each database the dashboard can switch between, by its connection's
/// name, else its URL.
fn storageKey() []const u8 {
    return Vapor.fmtln("ryven.project_name.{s}", .{if (connection_name.len > 0) connection_name else connection});
}

const State = union(enum) {
    loading,
    ready: Answer,
    /// `code` is Postgres's error code, or empty when the backend did not
    /// answer at all.
    failed: struct { code: []const u8, message: []const u8 },
};

/// One of the `/stats` answers, as it last came back.
pub const Section = struct {
    path: []const u8,
    /// Holds `state`; reset for each answer.
    arena: std.heap.ArenaAllocator = undefined,
    state: State = .loading,

    pub fn take(result: Vapor.Fetch.Result, section: *Section) void {
        _ = section.arena.reset(.retain_capacity);
        const arena = section.arena.allocator();
        section.state = switch (result) {
            .ok => |resp| if (Answer.parse(arena, resp.body)) |answer|
                .{ .ready = answer }
            else |_|
                .{ .failed = .{ .code = "", .message = "The backend's answer could not be read." } },
            .err => |resp| if (resp.kind == .http)
                failure(arena, resp.body)
            else
                .{ .failed = .{ .code = "", .message = "The backend could not be reached." } },
        };
    }

    /// Postgres's `{code, message}`, or the body as it is.
    fn failure(arena: std.mem.Allocator, body: []const u8) State {
        const Pg = struct { code: []const u8 = "", message: []const u8 = "" };
        const parsed = std.json.parseFromSliceLeaky(Pg, arena, body, .{ .ignore_unknown_fields = true }) catch
            return .{ .failed = .{ .code = "", .message = arena.dupe(u8, body) catch "" } };
        return .{ .failed = .{ .code = parsed.code, .message = parsed.message } };
    }
};

/// A `{columns, rows}` answer, read by column name.
pub const Answer = struct {
    columns: []const []const u8,
    rows: []const []const std.json.Value,

    fn parse(arena: std.mem.Allocator, body: []const u8) !Answer {
        const root = try std.json.parseFromSliceLeaky(std.json.Value, arena, body, .{});
        const columns_json = (root.object.get("columns") orelse return error.NoColumns).array.items;
        const rows_json = (root.object.get("rows") orelse return error.NoRows).array.items;
        const columns = try arena.alloc([]const u8, columns_json.len);
        for (columns_json, columns) |c, *name| name.* = c.object.get("name").?.string;
        const rows = try arena.alloc([]const std.json.Value, rows_json.len);
        for (rows_json, rows) |r, *row| row.* = r.array.items;
        return .{ .columns = columns, .rows = rows };
    }

    pub fn get(answer: Answer, row: []const std.json.Value, name: []const u8) std.json.Value {
        for (answer.columns, 0..) |column, i| {
            if (std.mem.eql(u8, column, name)) return row[i];
        }
        return .null;
    }
};

pub fn int(value: std.json.Value) ?i64 {
    return switch (value) {
        .integer => |i| i,
        .float => |f| @intFromFloat(f),
        .number_string, .string => |s| std.fmt.parseInt(i64, s, 10) catch null,
        else => null,
    };
}

pub fn float(value: std.json.Value) ?f64 {
    return switch (value) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .number_string, .string => |s| std.fmt.parseFloat(f64, s) catch null,
        else => null,
    };
}

pub fn text(value: std.json.Value) []const u8 {
    return switch (value) {
        .string, .number_string => |s| s,
        else => "",
    };
}

var database: Section = .{ .path = "/stats/database" };
var activity: Section = .{ .path = "/stats/activity" };
var tables: Section = .{ .path = "/stats/tables" };
var queries: Section = .{ .path = "/stats/queries" };
const sections = [_]*Section{ &database, &activity, &tables, &queries };

/// Asked for once on opening the page, not on every refresh: the advisors'
/// checks read every catalog, and errors come in their own time.
var advisors: Section = .{ .path = "/stats/advisors" };

/// The error groups, counted: how many are unresolved, and when the
/// latest was seen (Unix milliseconds, 0 for none).
const ErrorsSeen = union(enum) {
    loading,
    failed,
    ready: struct { unresolved: usize, last_seen: i64 },
};
var errors_seen: ErrorsSeen = .loading;

// ── The last hour, day or week ──────────────────────────────────────────

/// How far back the charts look; the backend sends a day or a week in
/// buckets of several samples. Kept in this browser.
const Range = enum {
    hour,
    day,
    week,

    fn minutes(r: Range) i64 {
        return switch (r) {
            .hour => 60,
            .day => 24 * 60,
            .week => 7 * 24 * 60,
        };
    }
};
const range_key = "ryven.chart_range";
var shown_range: Range = .hour;

fn showRange(r: Range) void {
    if (r == shown_range) return;
    shown_range = r;
    Vapor.store(range_key, @tagName(r));
    history.drawn = null;
    loadHistory();
}

fn loadHistory() void {
    Vapor.fetch(backend.url(Vapor.fmtln("/stats/history?range={s}", .{@tagName(shown_range)})), .{
        .method = .GET,
        .use_credentials = true,
    }).handle(history.take, .{});
}

/// One of `/stats/history`'s samples: the rates over one interval, and
/// the gauges at its end.
const Sample = struct {
    seconds_ago: i64 = 0,
    commits_per_second: f64 = 0,
    rollbacks_per_second: f64 = 0,
    cache_hit_ratio: ?f64 = null,
    rows_read_per_second: f64 = 0,
    rows_inserted_per_second: f64 = 0,
    rows_updated_per_second: f64 = 0,
    rows_deleted_per_second: f64 = 0,
    deadlocks: i64 = 0,
    temp_bytes_per_second: f64 = 0,
    connections: i64 = 0,
    active: i64 = 0,
    waiting_locks: i64 = 0,
};

const history = struct {
    /// Holds `samples`; reset for each answer.
    var arena: std.heap.ArenaAllocator = undefined;
    var samples: []const Sample = &.{};
    /// What one sample stands for: 10 s, or a bucket of a day's or a
    /// week's.
    var interval: i64 = sample_seconds;
    /// Whether an answer has come, so the page can say the charts are
    /// collecting only once it knows.
    var loaded = false;
    /// The newest sample the charts were drawn from, so an answer with
    /// nothing new draws nothing.
    var drawn: ?Sample = null;

    fn take(result: Vapor.Fetch.Result) void {
        const body = switch (result) {
            .ok => |resp| resp.body,
            .err => return,
        };
        _ = arena.reset(.retain_capacity);
        const Parsed = struct { interval_seconds: i64 = sample_seconds, samples: []const Sample = &.{} };
        const parsed = std.json.parseFromSliceLeaky(Parsed, arena.allocator(), body, .{ .ignore_unknown_fields = true }) catch {
            samples = &.{};
            return;
        };
        samples = parsed.samples;
        interval = parsed.interval_seconds;
        loaded = true;
        const newest = latest() orelse return;
        if (drawn) |d| {
            var a = d;
            var b = newest;
            a.seconds_ago = 0;
            b.seconds_ago = 0;
            if (std.meta.eql(a, b)) return;
        }
        drawn = newest;
        drawCharts();
    }

    fn latest() ?Sample {
        return if (samples.len > 0) samples[samples.len - 1] else null;
    }
};

/// A chart redrawn from new samples. Each drawing gets a fresh chart in
/// its own arena, as the chart keeps what it builds until it is thrown
/// away; the drawing before stays alive until the page has shown this
/// one, as the page last rendered from it.
const Plot = struct {
    arenas: [2]std.heap.ArenaAllocator = undefined,
    side: u1 = 0,
    chart: Chart = undefined,
    drawn: bool = false,

    fn init(plot: *Plot) void {
        plot.arenas = .{ .init(Vapor.lib.allocator_global), .init(Vapor.lib.allocator_global) };
    }

    /// The memory for the next drawing's points.
    fn begin(plot: *Plot) std.mem.Allocator {
        plot.side +%= 1;
        _ = plot.arenas[plot.side].reset(.retain_capacity);
        return plot.arenas[plot.side].allocator();
    }

    /// A new chart for the points from `begin`, as wide as the last.
    fn chartFor(plot: *Plot, config: Chart.Config) *Chart {
        var c = config;
        if (plot.drawn) {
            c.width = plot.chart.config.width;
            c.animate = false;
        }
        plot.chart = .init(plot.arenas[plot.side].allocator(), c);
        plot.drawn = true;
        return &plot.chart;
    }
};

var transactions_plot: Plot = .{};
var rows_written_plot: Plot = .{};
var rows_read_plot: Plot = .{};
var rollbacks_plot: Plot = .{};
var cache_plot: Plot = .{};
var active_plot: Plot = .{};
var temp_plot: Plot = .{};
var locks_plot: Plot = .{};
var operations_plot: Plot = .{};
const plots = [_]*Plot{ &transactions_plot, &rows_written_plot, &rows_read_plot, &rollbacks_plot, &cache_plot, &active_plot, &temp_plot, &locks_plot, &operations_plot };

/// The bar charts show the window in this many bars.
const buckets = 30;

/// The minutes the charts span: the whole range once the backend has
/// samples that old, until then from its first, and at least 10.
fn windowMinutes() i64 {
    const oldest = if (history.samples.len > 0) history.samples[0].seconds_ago else 0;
    return std.math.clamp(@divFloor(oldest + history.interval + 59, 60), 10, shown_range.minutes());
}

/// "1 hour ago", "45 min ago", "7 days ago": the charts' left edge.
fn windowLabel() []const u8 {
    const minutes = windowMinutes();
    if (minutes < 60) return Vapor.fmtln("{d} min ago", .{minutes});
    if (minutes == 60) return "1 hour ago";
    if (minutes < 48 * 60) return Vapor.fmtln("{d} hours ago", .{@divFloor(minutes + 30, 60)});
    return Vapor.fmtln("{d} days ago", .{@divFloor(minutes + 720, 1440)});
}

fn bucketSeconds() i64 {
    return @divTrunc(windowMinutes() * 60, buckets);
}

// The theme's chart colours: black in the light theme, orange in the dark,
// as the header is; under the pointer a bar turns the other (orange in the
// light theme, white in the dark).
const accent: Vapor.Types.Color = .palette(.chart_1);
const bar_color: Vapor.Types.Color = .transparentize(.palette(.chart_1), 0.85);
/// The charts wait for a minute of samples: a few at the right edge of a
/// ten-minute window read as a broken chart, not an early one. Until then
/// they are blank, and `Collecting` says when they begin.
const first_samples = 6;
const sample_seconds = 10;

/// Over an hour only: a day or a week holds whatever there is, the
/// samples of earlier runs too.
fn collecting() bool {
    return shown_range == .hour and history.samples.len < first_samples;
}

/// What a chart shows of a sample.
const Measure = *const fn (Sample) ?f64;

fn commits(s: Sample) ?f64 {
    return s.commits_per_second;
}
fn rollbacks(s: Sample) ?f64 {
    return s.rollbacks_per_second;
}
fn active(s: Sample) ?f64 {
    return @floatFromInt(s.active);
}
fn waitingLocks(s: Sample) ?f64 {
    return @floatFromInt(s.waiting_locks);
}
fn cacheHits(s: Sample) ?f64 {
    return if (s.cache_hit_ratio) |r| r * 100 else null;
}
fn tempBytes(s: Sample) ?f64 {
    return s.temp_bytes_per_second;
}
fn rowsRead(s: Sample) ?f64 {
    return s.rows_read_per_second;
}
fn rowsInserted(s: Sample) ?f64 {
    return s.rows_inserted_per_second;
}
fn rowsUpdated(s: Sample) ?f64 {
    return s.rows_updated_per_second;
}
/// Inserted, updated and deleted together; beside rows read, the hour's
/// writes against its reads.
fn rowsWritten(s: Sample) ?f64 {
    return s.rows_inserted_per_second + s.rows_updated_per_second + s.rows_deleted_per_second;
}
fn rowsDeleted(s: Sample) ?f64 {
    return s.rows_deleted_per_second;
}

fn drawCharts() void {
    drawBars(&transactions_plot, "Commits", commits, perSecond);
    drawBars(&rows_read_plot, "Rows read", rowsRead, perSecond);
    drawBars(&rows_written_plot, "Rows written", rowsWritten, perSecond);
    drawBars(&rollbacks_plot, "Rollbacks", rollbacks, perSecond);
    drawLines(&cache_plot, &.{.{ .name = "Cache hits", .color = accent, .of = cacheHits }}, percent, false);
    drawLines(&active_plot, &.{.{ .name = "Active", .color = accent, .of = active }}, whole, false);
    drawLines(&temp_plot, &.{.{ .name = "Temp files", .color = accent, .of = tempBytes }}, bytesPerSecond, false);
    drawLines(&locks_plot, &.{.{ .name = "Waiting", .color = accent, .of = waitingLocks }}, whole, false);
    drawLines(&operations_plot, &.{
        .{ .name = "Read", .color = accent, .of = rowsRead },
        .{ .name = "Inserted", .color = .palette(.chart_2), .of = rowsInserted },
        .{ .name = "Updated", .color = .palette(.chart_3), .of = rowsUpdated },
        .{ .name = "Deleted", .color = .palette(.chart_4), .of = rowsDeleted },
    }, perSecond, true);
}

/// The hour as bars, each the mean of its bucket's samples; a bucket
/// with none is 0.
fn drawBars(plot: *Plot, name: []const u8, of: Measure, format: Chart.Formatter) void {
    const arena = plot.begin();
    var sums: [buckets]f64 = @splat(0);
    var counts: [buckets]u32 = @splat(0);
    const bucket_seconds = bucketSeconds();
    for (history.samples) |s| {
        if (s.seconds_ago < 0 or s.seconds_ago >= bucket_seconds * buckets) continue;
        const bucket = buckets - 1 - @as(usize, @intCast(@divFloor(s.seconds_ago, bucket_seconds)));
        sums[bucket] += of(s) orelse continue;
        counts[bucket] += 1;
    }
    const points: []Chart.Point = if (collecting()) &.{} else arena.alloc(Chart.Point, buckets) catch return;
    for (points, 0..) |*p, i| p.* = .{
        .x = @floatFromInt(i + 1),
        .y = if (counts[i] == 0) 0 else sums[i] / @as(f64, @floatFromInt(counts[i])),
    };
    const chart = plot.chartFor(.{
        .height = 160,
        .width = 280,
        .margin = .{ .top = 20, .bottom = 0, .left = 0, .right = 0 },
        .empty_text = "",
        .zoom = .none,
    });
    chart.addSeries(.bar, name, points, .{
        .color = bar_color,
        .hovered_color = .palette(.chart_2),
    }) catch return;
    chart.xAxis(.{ .formatter = bucketAgo, .show_axis_line = false, .show_axis_ticks = false, .grid = false, .tick_count = 0 });
    chart.yAxis(.{ .formatter = format, .show_axis_line = false, .show_axis_ticks = false, .grid = false, .tick_count = 0, .scale = .{ .domain = .auto_zero } });
    chart.build() catch {};
}

const LineSpec = struct {
    name: []const u8,
    color: Vapor.Types.Color,
    /// Null leaves the sample out.
    of: Measure,
};

/// The hour as lines, a point per sample at its minutes ago.
fn drawLines(plot: *Plot, specs: []const LineSpec, format: Chart.Formatter, big: bool) void {
    const arena = plot.begin();
    const chart = plot.chartFor(.{
        .height = if (big) 320 else 120,
        .width = 600,
        .show_line = true,
        .show_bottom_line = !big,
        .margin = .{ .top = if (big) 20 else 8, .bottom = if (big) 28 else 8, .left = if (big) 64 else 48, .right = 8 },
        .empty_text = "",
        .tooltip_total = false,
    });
    var top: f64 = 0;
    for (specs) |spec| {
        var points: std.ArrayList(Chart.Point) = .empty;
        var previous_ago: ?i64 = null;
        for (if (collecting()) &.{} else history.samples) |s| {
            // Samples missing for longer than two intervals: ryven was not
            // running, so the line breaks rather than join across.
            if (previous_ago) |before| if (before - s.seconds_ago > 2 * history.interval) {
                points.append(arena, .{ .x = -@as(f64, @floatFromInt(before + s.seconds_ago)) / 120, .y = std.math.nan(f64) }) catch return;
            };
            previous_ago = s.seconds_ago;
            const y = spec.of(s) orelse continue;
            top = @max(top, y);
            points.append(arena, .{ .x = -@as(f64, @floatFromInt(s.seconds_ago)) / 60, .y = y }) catch return;
        }
        // A lone line is shaded beneath, faintly; several stay lines, so
        // they can be told apart.
        chart.addSeries(if (specs.len == 1) .area else .line, spec.name, points.items, .{
            .color = spec.color,
            .show_dots = false,
            .stroke_width = 1.5,
            .fill_opacity = 0.08,
        }) catch return;
    }
    chart.xAxis(.{
        .formatter = minutesAgo,
        .tick_count = if (big) 7 else 4,
        .show_axis_ticks = false,
        .show_axis_line = false,
        .color = .palette(.border_color_light),
        .scale = .{ .padding = 0, .nice = false, .domain = .{ .manual = .{ -@as(f64, @floatFromInt(windowMinutes())), 0 } } },
    });
    // A line flat at 0 still gets an axis from 0 up.
    chart.yAxis(.{ .formatter = format, .tick_count = if (big) 6 else 3, .show_axis_line = false, .scale = .{ .domain = if (top == 0) .{ .manual = .{ 0, 1 } } else .auto_zero } });
    if (big and !collecting()) chart.legend(.{ .position = .top_right, .direction = .row, .text_color = .palette(.text_color) });
    chart.build() catch {};
}

// ── Formatting ──────────────────────────────────────────────────────────

pub fn bytes(n: ?i64) []const u8 {
    const value = n orelse return "–";
    return bytesOf(@floatFromInt(value), Vapor.arena(.frame).alloc(u8, 32) catch return "");
}

/// "512 B", "1.4 MB", written into `buf`.
fn bytesOf(value: f64, buf: []u8) []const u8 {
    const units = [_][]const u8{ "B", "kB", "MB", "GB", "TB" };
    var size = value;
    var unit: usize = 0;
    while (size >= 1024 and unit + 1 < units.len) : (unit += 1) size /= 1024;
    if (unit == 0) {
        const n = whole(size, buf);
        if (n.len + 2 > buf.len) return n;
        @memcpy(buf[n.len..][0..2], " B");
        return buf[0 .. n.len + 2];
    }
    return std.fmt.bufPrint(buf, "{d:.1} {s}", .{ size, units[unit] }) catch "";
}

/// "4.2s", "12m", "3h 5m", "2d 4h".
pub fn duration(seconds: ?f64) []const u8 {
    const s = seconds orelse return "–";
    if (s < 60) return Vapor.fmtln("{d:.1}s", .{s});
    const whole_seconds: u64 = @intFromFloat(s);
    if (whole_seconds < 3600) return Vapor.fmtln("{d}m", .{whole_seconds / 60});
    if (whole_seconds < 86400) return Vapor.fmtln("{d}h {d}m", .{ whole_seconds / 3600, whole_seconds % 3600 / 60 });
    return Vapor.fmtln("{d}d {d}h", .{ whole_seconds / 86400, whole_seconds % 86400 / 3600 });
}

pub fn ago(seconds: ?i64) []const u8 {
    const s = seconds orelse return "never";
    return Vapor.fmtln("{s} ago", .{duration(@floatFromInt(s))});
}

/// "1 table", "3 tables".
fn plural(n: ?i64, comptime noun: []const u8) []const u8 {
    return Vapor.fmtln("{s} " ++ noun ++ "{s}", .{ count(n), if (n == 1) "" else "s" });
}

pub fn count(n: ?i64) []const u8 {
    return Vapor.fmtln("{d}", .{n orelse return "–"});
}

// The charts' formatters, which write into the chart's buffer.

fn perSecond(value: f64, buf: []u8) []const u8 {
    if (value >= 1000) return std.fmt.bufPrint(buf, "{d:.1}k/s", .{value / 1000}) catch "";
    return std.fmt.bufPrint(buf, "{d:.1}/s", .{value}) catch "";
}

/// A count; an axis's ticks between counts get a decimal.
fn whole(value: f64, buf: []u8) []const u8 {
    if (value == @round(value)) return std.fmt.bufPrint(buf, "{d:.0}", .{value}) catch "";
    return std.fmt.bufPrint(buf, "{d:.1}", .{value}) catch "";
}

fn percent(value: f64, buf: []u8) []const u8 {
    return std.fmt.bufPrint(buf, "{d:.1}%", .{value}) catch "";
}

fn bytesPerSecond(value: f64, buf: []u8) []const u8 {
    if (buf.len < 3) return "";
    const b = bytesOf(value, buf[0 .. buf.len - 2]);
    @memcpy(buf[b.len..][0..2], "/s");
    return buf[0 .. b.len + 2];
}

fn minutesAgo(value: f64, buf: []u8) []const u8 {
    const minutes: i64 = @intFromFloat(@round(-value));
    if (minutes <= 0) return std.fmt.bufPrint(buf, "now", .{}) catch "";
    if (minutes < 120) return std.fmt.bufPrint(buf, "{d} min ago", .{minutes}) catch "";
    if (minutes < 48 * 60) return std.fmt.bufPrint(buf, "{d} h ago", .{@divFloor(minutes + 30, 60)}) catch "";
    return std.fmt.bufPrint(buf, "{d} d ago", .{@divFloor(minutes + 720, 1440)}) catch "";
}

/// The `x`th bucket of `drawBars`, 1 the oldest.
fn bucketAgo(value: f64, buf: []u8) []const u8 {
    const bucket: i64 = @intFromFloat(@round(value));
    const newest = (buckets - bucket) * bucketSeconds();
    return std.fmt.bufPrint(buf, "{s}–{s} ago", .{ shortAgo(newest), shortAgo(newest + bucketSeconds()) }) catch "";
}

/// "40s", "6m", "5h", "2d", in static memory: for the bucket labels only.
fn shortAgo(seconds: i64) []const u8 {
    const S = struct {
        var bufs: [2][16]u8 = undefined;
        var next: u1 = 0;
    };
    S.next +%= 1;
    const buf = &S.bufs[S.next];
    if (seconds < 60) return std.fmt.bufPrint(buf, "{d}s", .{seconds}) catch "";
    if (seconds < 3600) return std.fmt.bufPrint(buf, "{d}m", .{@divFloor(seconds, 60)}) catch "";
    if (seconds < 2 * 86400) return std.fmt.bufPrint(buf, "{d}h", .{@divFloor(seconds, 3600)}) catch "";
    return std.fmt.bufPrint(buf, "{d}d", .{@divFloor(seconds, 86400)}) catch "";
}

/// The newest sample's value, as `format` writes it.
fn latestValue(of: Measure, format: Chart.Formatter) []const u8 {
    const s = history.latest() orelse return "–";
    const value = of(s) orelse return "–";
    return format(value, Vapor.arena(.frame).alloc(u8, 32) catch return "");
}

// ── Lifecycle ───────────────────────────────────────────────────────────

/// While the page is open; the refresh stops when it closes.
var open = false;

/// The connection, without its password, from `/stats/connection`.
var connection: []const u8 = "";
/// Whether the backend refuses changes (READ_ONLY=1); a page hides what
/// it would refuse. From `/stats/connection` too.
pub var read_only = false;
var connection_arena: std.heap.ArenaAllocator = undefined;

pub fn init() void {
    for (sections) |section| section.arena = .init(Vapor.lib.allocator_global);
    advisors.arena = .init(Vapor.lib.allocator_global);
    history.arena = .init(Vapor.lib.allocator_global);
    connection_arena = .init(Vapor.lib.allocator_global);
    for (plots) |plot| plot.init();
    if (Vapor.load([]const u8, range_key)) |saved| shown_range = std.meta.stringToEnum(Range, saved) orelse .hour;
    drawCharts();
    Vapor.Page(.{ .route = "/" }, render, null);
}

/// `/stats/connection`, once: for any page that needs the connection or
/// `read_only`.
pub fn loadConnection() void {
    if (connection.len > 0) return;
    Vapor.fetch(backend.url("/stats/connection"), .{
        .method = .GET,
        .use_credentials = true,
    }).handle(takeConnection, .{});
}

fn mount() void {
    open = true;
    loadConnection();
    Vapor.fetch(backend.url(advisors.path), .{
        .method = .GET,
        .use_credentials = true,
    }).handle(Section.take, .{&advisors});
    Vapor.fetch(backend.url("/errors/groups"), .{
        .method = .GET,
        .use_credentials = true,
    }).handle(takeErrors, .{});
    refresh();
}

fn unmount() void {
    open = false;
    Vapor.lib.cancelTimeout("overview-refresh");
}

fn refresh() void {
    for (sections) |section| {
        Vapor.fetch(backend.url(section.path), .{
            .method = .GET,
            .use_credentials = true,
        }).handle(Section.take, .{section});
    }
    loadHistory();
    Vapor.timeout("overview-refresh", refresh_ms, tick, .{});
}

fn tick() void {
    if (open) refresh();
}

fn takeErrors(result: Vapor.Fetch.Result) void {
    const body = switch (result) {
        .ok => |resp| resp.body,
        .err => {
            errors_seen = .failed;
            return;
        },
    };
    const Group = struct { status: []const u8 = "", last_seen: []const u8 = "0" };
    var arena = std.heap.ArenaAllocator.init(Vapor.lib.allocator_global);
    defer arena.deinit();
    const groups = std.json.parseFromSliceLeaky([]const Group, arena.allocator(), body, .{ .ignore_unknown_fields = true }) catch {
        errors_seen = .failed;
        return;
    };
    var unresolved: usize = 0;
    var last_seen: i64 = 0;
    for (groups) |g| {
        if (std.mem.eql(u8, g.status, "unresolved")) unresolved += 1;
        last_seen = @max(last_seen, (std.fmt.parseInt(i64, g.last_seen, 10) catch 0) * 1000);
    }
    errors_seen = .{ .ready = .{ .unresolved = unresolved, .last_seen = last_seen } };
}

fn takeConnection(result: Vapor.Fetch.Result) void {
    const body = switch (result) {
        .ok => |resp| resp.body,
        .err => return,
    };
    _ = connection_arena.reset(.retain_capacity);
    const Parsed = struct { url: []const u8 = "", read_only: bool = false, name: ?[]const u8 = null };
    const parsed = std.json.parseFromSliceLeaky(Parsed, connection_arena.allocator(), body, .{ .ignore_unknown_fields = true }) catch return;
    connection = parsed.url;
    read_only = parsed.read_only;
    connection_name = parsed.name orelse "";
    project_name = Vapor.load([]const u8, storageKey()) orelse "";
}

// ── The project's name ──────────────────────────────────────────────────

/// What this browser calls the project; empty for the connection's name.
var project_name: []const u8 = "";
/// The config file's name for the connection (`ryven staging`), if it
/// came from one; else the database's name stands in.
var connection_name: []const u8 = "";
var renaming = false;
var name_draft: []const u8 = "";

fn databaseName() []const u8 {
    return switch (database.state) {
        .ready => |a| if (a.rows.len > 0) text(a.get(a.rows[0], "database")) else "",
        else => "",
    };
}

fn shownName() []const u8 {
    if (project_name.len > 0) return project_name;
    if (connection_name.len > 0) return connection_name;
    const name = databaseName();
    return if (name.len > 0) name else "ryven";
}

fn startRenaming() void {
    name_draft = shownName();
    renaming = true;
}

/// An empty name goes back to the connection's, or the database's.
fn saveName() void {
    const name = std.mem.trim(u8, name_draft, " \t\r\n");
    project_name = Vapor.persist.dupe(name);
    Vapor.store(storageKey(), project_name);
    renaming = false;
}

fn nameKey(evt: *Vapor.Event) void {
    const key = evt.key();
    if (std.mem.eql(u8, key, "Enter")) saveName();
    if (std.mem.eql(u8, key, "Escape")) renaming = false;
}

// ── Page ────────────────────────────────────────────────────────────────

pub fn render() void {
    Stack()
        .onMount(mount, .{})
        .onDestroy(unmount, .{})
        .width(.percent(100))
        .padding(.all(28))
        .responsive(.mobile, .{ .padding = .all(16) })
        .spacing(48)
        .children({
        Hero();
        Totals();
        Activity();
        Metrics();
        SessionsNow();
        SlowQueries();
        Upkeep();
        Vapor.Spacer(64).end();
    });
}

/// The name, the connection and the vitals; beside them, the server.
fn Hero() void {
    Box()
        .width(.percent(100))
        .wrap(.wrap)
        .spacing(32)
        .layout(.x_even_center)
        .padding(.xy(64, 32))
        .responsive(.mobile, .{ .padding = .xy(0, 8) })
        .children({
        Stack()
            // min-width 0: a long name or connection wraps on a phone,
            // rather than widening the column past the screen.
            .inlineStyle("flex: 1 1 420px; min-width: 0;", .{})
            .spacing(32)
            .layout(.left_center)
            .children({
            Stack()
                .spacing(8)
                .children({
                Title();
                Row()
                    .layout(.left_center)
                    .wrap(.wrap)
                    .spacing(12)
                    .children({
                    Tooltip.create(.{
                        .position = .bottom_left,
                        .stroke_color = .transparent,
                        .background = .transparent,
                        .border = .none,
                    }).Trigger(ConnectionTrigger, .{})
                        .Component(Keys, .{})
                        .end();
                    if (connection.len > 0) CopyConnection();
                });
            });
            Glance();
        });

        Stack()
            .inlineStyle("flex: 1 1 320px; min-height: 240px;", .{})
            .layout(.center)
            .padding(.all(24))
            .layer(.dot(2, 12, .palette(.text_color)))
            .children({
            Server();
        });
    });
}

fn Title() void {
    if (renaming) {
        Row()
            .layout(.left_center)
            .spacing(8)
            .children({
            Vapor.TextField(.string)
                .bind(&name_draft)
                .placeholder(databaseName())
                .fontFamily("Bruno Ace")
                .font(36, 100, .palette(.text_color))
                .background(.transparent)
                .border(.bottom(1, .palette(.text_color)))
                .attribute("aria-label", "Project name")
                .focus()
                .onEvent(.keydown, nameKey, .{})
                .end();
            ButtonCtx(saveName, .{})
                .attribute("aria-label", "Save the name")
                .padding(.all(6))
                .background(.transparent)
                .children({
                Icon(.check).font(20, 300, .palette(.text_color)).end();
            });
        });
        return;
    }
    Row()
        .layout(.left_center)
        .spacing(12)
        .children({
        Text(shownName())
            .fontFamily("Bruno Ace")
            .font(52, 100, .palette(.text_color))
            // Smaller on a phone, and a long name breaks.
            .inlineStyle("font-size: clamp(32px, 10vw, 52px); overflow-wrap: anywhere;", .{})
            .end();
        ButtonCtx(startRenaming, .{})
            .attribute("aria-label", "Rename this project")
            .attribute("title", "Rename (kept in this browser)")
            .padding(.all(6))
            .background(.transparent)
            .children({
            Icon(.pencil).font(16, 300, Theme.text_muted).end();
        });
    });
}

fn ConnectionTrigger() void {
    Box()
        .layout(.left_center)
        .spacing(8)
        .items(.{
        Icon(.plugin).font(18, 300, .palette(.text_color)),
        Text(if (connection.len > 0) connection else "Connecting…")
            .font(18, 300, .palette(.text_color))
            .inlineStyle("overflow-wrap: anywhere; min-width: 0;", .{}),
    });
}

fn copy(value: []const u8) void {
    Vapor.Clipboard.copy(value);
    Toast.success(.{ .title = "Copied", .description = "Copied to the clipboard" });
}

fn token(value: []const u8) void {
    ButtonCtx(copy, .{value})
        .layout(.left_center)
        .padding(.all(4))
        .border(.thin(.palette(.border_color_light)))
        .width(.expand)
        .hover(.{
            .background = .palette(.highlight_color),
        })
        .children({
        Text(value)
            .fontFamily("Barlow")
            .font(16, 300, .palette(.text_color))
            .ellipsis(.dot)
            .end();
    });
}

fn CopyConnection() void {
    ButtonCtx(copy, .{connection})
        .ariaLabel("Copy the database URL")
        .layout(.center)
        .spacing(6)
        .padding(.xy(10, 5))
        .pointer()
        .background(.transparent)
        .border(.thin(.palette(.border_color_light)))
        .textColor(.palette(.text_color))
        .hover(.{ .background = .palette(.text_color), .text_color = .palette(.background) })
        .children({
        Icon(.clipboard).font(13, 400, null).end();
        Text("Copy URL").font(13, 300, null).end();
    });
}

/// Under the connection, on hover: what to copy to reach the database.
fn Keys() void {
    const width: f32 = 512;
    Stack()
        .layout(.top_left)
        .spacing(8)
        .background(.palette(.background))
        .width(.px(width))
        .zIndex(1000)
        .mr(-width)
        .padding(.all(8))
        .border(.thin(.palette(.border_color_light)))
        .children({
        Text("Database URL").font(16, 600, .palette(.text_color)).end();
        token(connection);
        Text("psql").font(16, 600, .palette(.text_color)).end();
        token(Vapor.fmtln("psql \"{s}\"", .{connection}));
        Text("The password is left out.").font(13, 300, Theme.text_muted).end();
    });
}

/// The database's one row, once it has come back.
fn databaseRow() ?struct { a: Answer, row: []const std.json.Value } {
    return switch (database.state) {
        .ready => |a| if (a.rows.len > 0) .{ .a = a, .row = a.rows[0] } else null,
        else => null,
    };
}

/// "Healthy", or the first thing that needs looking at, and the page that
/// shows more of it.
const Health = struct { ok: bool, reason: []const u8, href: ?[]const u8 = null };

fn health(a: Answer, row: []const std.json.Value) Health {
    const critical = advisorCount(.critical);
    if (critical > 0) return .{ .ok = false, .reason = Vapor.fmtln("{d} critical advisor{s}", .{ critical, if (critical == 1) "" else "s" }), .href = "/advisors" };
    const connections = int(a.get(row, "connections")) orelse 0;
    const max = int(a.get(row, "max_connections")) orelse 0;
    if (max > 0 and connections * 5 >= max * 4) return .{ .ok = false, .reason = Vapor.fmtln("Connections at {d}% of the maximum", .{@divFloor(connections * 100, max)}), .href = "/sessions" };
    const waiting = int(a.get(row, "waiting_locks")) orelse 0;
    if (waiting > 0) return .{ .ok = false, .reason = Vapor.fmtln("{d} lock{s} waiting", .{ waiting, if (waiting == 1) "" else "s" }), .href = "/sessions" };
    const longest = int(a.get(row, "longest_transaction_seconds")) orelse 0;
    if (longest >= 300) return .{ .ok = false, .reason = Vapor.fmtln("A transaction open for {s}", .{duration(@floatFromInt(longest))}), .href = "/sessions" };
    if (float(a.get(row, "cache_hit_ratio"))) |hit| {
        if (hit < 0.99) return .{ .ok = false, .reason = Vapor.fmtln("Cache hits at {d:.1}%", .{hit * 100}) };
    }
    return .{ .ok = true, .reason = Vapor.fmtln("Up {s}", .{duration(float(a.get(row, "uptime_seconds")))}) };
}

const AdvisorLevel = enum { critical, warning, info };

fn advisorCount(level: AdvisorLevel) usize {
    const a = switch (advisors.state) {
        .ready => |a| a,
        else => return 0,
    };
    var n: usize = 0;
    for (a.rows) |row| {
        if (std.mem.eql(u8, text(a.get(row, "level")), @tagName(level))) n += 1;
    }
    return n;
}

/// The six things to know on opening the page, each a link to more where
/// there is a page for it.
fn Glance() void {
    const db = databaseRow() orelse return switch (database.state) {
        .failed => |f| Problem(f.message),
        .ready => Problem("Postgres has no statistics for this database."),
        .loading => Text("Loading…").font(16, 300, Theme.text_secondary).end(),
    };
    const a = db.a;
    const row = db.row;
    Box().wrap(.wrap).width(.percent(100)).spacing(28).children({
        const h = health(a, row);
        StatusBox(.heart, "Status", if (h.ok) "Healthy" else "Needs attention", h.reason, h.href, !h.ok);
        StatusBox(.database, "Size", bytes(int(a.get(row, "size_bytes"))), largestTable(), "/database", false);
        AdvisorsBox();
        ErrorsBox();
        TopQueryBox();
        ArchiveBox(a, row);
    });
}

/// "largest: orders, 12.1 MB", from the tables, which come largest first.
fn largestTable() []const u8 {
    return switch (tables.state) {
        .ready => |t| if (t.rows.len > 0)
            Vapor.fmtln("largest {s}, {s}", .{ text(t.get(t.rows[0], "table_name")), bytes(int(t.get(t.rows[0], "total_size"))) })
        else
            "no tables yet",
        else => "",
    };
}

fn AdvisorsBox() void {
    switch (advisors.state) {
        .loading => StatusBox(.lightbulb, "Advisors", "…", "", "/advisors", false),
        .failed => StatusBox(.lightbulb, "Advisors", "–", "could not check", "/advisors", false),
        .ready => {
            const critical = advisorCount(.critical);
            const warnings = advisorCount(.warning);
            const info = advisorCount(.info);
            const value = if (critical > 0)
                Vapor.fmtln("{d} critical", .{critical})
            else if (warnings > 0)
                Vapor.fmtln("{d} warning{s}", .{ warnings, if (warnings == 1) "" else "s" })
            else
                "All clear";
            const note = if (critical > 0 and warnings > 0)
                Vapor.fmtln("and {d} warning{s}", .{ warnings, if (warnings == 1) "" else "s" })
            else if (info > 0)
                Vapor.fmtln("{d} suggestion{s}", .{ info, if (info == 1) "" else "s" })
            else
                "nothing to fix";
            StatusBox(.lightbulb, "Advisors", value, note, "/advisors", critical > 0);
        },
    }
}

fn ErrorsBox() void {
    switch (errors_seen) {
        .loading => StatusBox(.bug, "Errors", "…", "", "/errors", false),
        .failed => StatusBox(.bug, "Errors", "–", "could not read them", "/errors", false),
        .ready => |e| StatusBox(
            .bug,
            "Errors",
            if (e.unresolved == 0) "None open" else Vapor.fmtln("{d} unresolved", .{e.unresolved}),
            if (e.last_seen == 0) "none reported" else Vapor.fmtln("last {s}", .{agoMs(e.last_seen)}),
            "/errors",
            false,
        ),
    }
}

fn TopQueryBox() void {
    switch (queries.state) {
        .loading => StatusBox(.speedometer2, "Top query", "…", "", "/queries", false),
        .failed => |f| StatusBox(.speedometer2, "Top query", "Not counted", if (std.mem.eql(u8, f.code, "42P01")) "pg_stat_statements is off" else "could not read them", "/queries", false),
        .ready => |q| if (q.rows.len == 0)
            StatusBox(.speedometer2, "Top query", "Nothing yet", "no statements counted", "/queries", false)
        else
            StatusBox(
                .speedometer2,
                "Top query",
                Vapor.fmtln("{d:.0}% of the time", .{float(q.get(q.rows[0], "percent_of_time")) orelse 0}),
                firstLine(text(q.get(q.rows[0], "query"))),
                "/queries",
                false,
            ),
    }
}

/// A statement's start, on one line, for a note.
fn firstLine(sql: []const u8) []const u8 {
    const trimmed = std.mem.trim(u8, sql, " \t\r\n");
    const end = std.mem.indexOfAny(u8, trimmed, "\r\n") orelse trimmed.len;
    return trimmed[0..@min(end, 48)];
}

/// WAL archiving: the nearest Postgres knows of a backup.
fn ArchiveBox(a: Answer, row: []const std.json.Value) void {
    const mode = text(a.get(row, "archive_mode"));
    if (std.mem.eql(u8, mode, "off")) {
        return StatusBox(.device_hdd_fill, "WAL archive", "Off", "back it up another way", "/wal", false);
    }
    const archived = int(a.get(row, "seconds_since_archived"));
    const failed = int(a.get(row, "seconds_since_archive_failure"));
    // A failure since the last success is the news.
    const failing = failed != null and (archived == null or failed.? < archived.?);
    StatusBox(
        .device_hdd_fill,
        "WAL archive",
        if (archived) |s| ago(s) else "Nothing yet",
        if (failing) Vapor.fmtln("failed {s}", .{ago(failed)}) else "archived",
        "/wal",
        failing,
    );
}

/// An icon in its box, a title and a value, and a note under them. With
/// `href` the whole of it opens that page; `alarm` sets the value in red.
fn StatusBox(icon: Vapor.IconTokens, title: []const u8, value: []const u8, note: []const u8, href: ?[]const u8, alarm: bool) void {
    if (href) |url| {
        Vapor.Link(.{ .url = url })
            .inlineStyle("flex: 1 1 240px; min-width: 0;", .{})
            .children({
            StatusContent(icon, title, value, note, true, alarm);
        });
    } else {
        Box()
            .inlineStyle("flex: 1 1 240px; min-width: 0;", .{})
            .children({
            StatusContent(icon, title, value, note, false, alarm);
        });
    }
}

fn StatusContent(icon: Vapor.IconTokens, title: []const u8, value: []const u8, note: []const u8, linked: bool, alarm: bool) void {
    Box()
        .width(.percent(100))
        .layout(.left_center)
        .spacing(16)
        .children({
        Box()
            .duration(100)
            .hover(.{
                .new_shadow = Vapor.Types.NewShadow.init().drop(8, 8, 0, .palette(.tint)),
                .border = .thin(.palette(.tint)),
                .text_color = .palette(.tint),
                .transform = .translate(-4, -4, .px),
            })
            .shadow(.card(.palette(.text_color)))
            .size(.squarePx(64))
            .layout(.center)
            .border(.thin(.palette(.text_color)))
            // A link's own blue otherwise.
            .textColor(.palette(.text_color))
            .inlineStyle("flex-shrink: 0;", .{})
            .children({
            Icon(icon).font(22, 300, null).end();
        });
        Stack()
            .spacing(2)
            .inlineStyle("min-width: 0;", .{})
            .children({
            Row()
                .layout(.left_center)
                .spacing(6)
                .children({
                Text(title).font(14, 300, .palette(.tint)).end();
                if (linked) Icon(.arrow_right).font(12, 300, .palette(.tint)).end();
            });
            Text(value)
                .fontFamily(mono)
                .font(18, 400, if (alarm) .palette(.danger) else .palette(.text_color))
                .end();
            // A blank note keeps its line, so the boxes stay level.
            Text(if (note.len > 0) note else "\u{00a0}")
                .font(13, 300, Theme.text_muted)
                .ellipsis(.dot)
                .end();
        });
    });
}

/// The card on the dotted field: the server, and how full it is.
fn Server() void {
    const db = databaseRow();
    var version: []const u8 = "PostgreSQL";
    if (db) |d| {
        // "17.11 (Debian 17.11-1.pgdg13+2)": the number is enough.
        const full = text(d.a.get(d.row, "version"));
        version = Vapor.fmtln("PostgreSQL {s}", .{full[0 .. std.mem.indexOfScalar(u8, full, ' ') orelse full.len]});
    }
    Stack()
        .layout(.left_center)
        .background(.palette(.background))
        .border(.thin(.palette(.border_color_light)))
        .width(.percent(100))
        .maxWidth(.px(360))
        .padding(.all(18))
        .shadow(Vapor.Types.NewShadow.init()
            .inset(0, -2, .transparentize(.black, 0.3))
            .drop(0, 1, 3, .transparentize(.black, 0.1)))
        .spacing(16)
        .children({
        // The host is in the connection line above; the card is the server.
        Stack()
            .spacing(4)
            .children({
            Box()
                .layout(.left_center)
                .spacing(12)
                .items(.{
                Icon(.geo).font(22, 300, .palette(.text_color)),
                Text(version).font(18, 300, .palette(.text_color)),
            });
            if (db) |d| Text(Vapor.fmtln("Up {s} · {s}", .{
                duration(float(d.a.get(d.row, "uptime_seconds"))),
                plural(int(d.a.get(d.row, "tables")), "table"),
            })).font(13, 300, Theme.text_muted).end();
        });
        if (db) |d| {
            const connections = int(d.a.get(d.row, "connections")) orelse 0;
            const max = int(d.a.get(d.row, "max_connections")) orelse 0;
            const hit = float(d.a.get(d.row, "cache_hit_ratio"));
            Meter(
                "Connections",
                Vapor.fmtln("{d} / {d}", .{ connections, max }),
                if (max > 0) @as(f64, @floatFromInt(connections)) / @as(f64, @floatFromInt(max)) else 0,
            );
            Meter("Cache hits", if (hit) |x| Vapor.fmtln("{d:.1}%", .{x * 100}) else "–", hit orelse 0);
            Text(Vapor.fmtln("{s} active · {s} idle in a transaction", .{
                count(int(d.a.get(d.row, "active"))),
                count(int(d.a.get(d.row, "idle_in_transaction"))),
            })).font(13, 300, Theme.text_muted).end();
        }
    });
}

/// A label and its value over a bar filled `share` (0 to 1) of the way.
pub fn Meter(label: []const u8, value: []const u8, share: f64) void {
    Stack()
        .width(.percent(100))
        .spacing(6)
        .children({
        Row()
            .width(.percent(100))
            .layout(.x_between_center)
            .children({
            Text(label).font(13, 300, .palette(.text_color)).end();
            Text(value).fontFamily(mono).font(13, 400, .palette(.text_color)).end();
        });
        Box()
            .width(.percent(100))
            .height(.px(6))
            .background(.palette(.highlight_color))
            .children({
            Box()
                .height(.percent(100))
                .background(.palette(.tint))
                .inlineStyle("width: {d:.1}%;", .{@min(@max(share, 0), 1) * 100})
                .end();
        });
    });
}

/// Postgres's running totals: what the database has done since its
/// statistics were reset, there on the first load.
fn Totals() void {
    const db = databaseRow() orelse return;
    const a = db.a;
    const row = db.row;
    const commits_n = int(a.get(row, "commits")) orelse 0;
    const rollbacks_n = int(a.get(row, "rollbacks")) orelse 0;
    const transactions = commits_n + rollbacks_n;
    const since = int(a.get(row, "seconds_since_stats_reset"));
    Stack()
        .width(.percent(100))
        .spacing(16)
        .children({
        Text(if (since) |s| Vapor.fmtln("Since the statistics were reset, {s}", .{ago(s)}) else "Since the statistics began")
            .font(14, 300, Theme.text_muted)
            .end();
        Box()
            .width(.percent(100))
            .wrap(.wrap)
            .spacing(28)
            .padding(.xy(0, 16))
            .border(.sharp(.{ .top = 1, .bottom = 1 }, .palette(.border_color_light)))
            .children({
            Total("Transactions", compact(transactions));
            Total("Rolled back", if (transactions > 0) Vapor.fmtln("{d:.1}%", .{@as(f64, @floatFromInt(rollbacks_n)) * 100 / @as(f64, @floatFromInt(transactions))}) else "–");
            Total("Deadlocks", count(int(a.get(row, "deadlocks"))));
            Total("Rows read", compact(int(a.get(row, "rows_read")) orelse 0));
            Total("Rows written", compact(int(a.get(row, "rows_written")) orelse 0));
            Total("Spilled to disk", bytes(int(a.get(row, "temp_bytes"))));
        });
    });
}

pub fn Total(label: []const u8, value: []const u8) void {
    Stack()
        .inlineStyle("flex: 1 1 120px;", .{})
        .spacing(4)
        .children({
        Text(label).font(13, 300, Theme.text_muted).end();
        Text(value).fontFamily(mono).font(22, 300, .palette(.text_color)).end();
    });
}

/// "950", "12.3k", "4.5M", "1.1B".
pub fn compact(n: i64) []const u8 {
    const v: f64 = @floatFromInt(n);
    if (n < 1000) return Vapor.fmtln("{d}", .{n});
    if (n < 1_000_000) return Vapor.fmtln("{d:.1}k", .{v / 1e3});
    if (n < 1_000_000_000) return Vapor.fmtln("{d:.1}M", .{v / 1e6});
    return Vapor.fmtln("{d:.1}B", .{v / 1e9});
}

/// "3h ago", for a Unix time in milliseconds.
fn agoMs(ms: i64) []const u8 {
    const seconds = @divFloor(Vapor.Kit.milliTimestamp() - ms, 1000);
    if (seconds < 60) return "just now";
    return ago(seconds);
}

/// The four bar charts: the hour, day or week at a glance.
fn Activity() void {
    Stack()
        .width(.percent(100))
        .spacing(12)
        .children({
        Row()
            .spacing(16)
            .attribute("role", "group")
            .ariaLabel("How far back the charts look")
            .children({
            for (std.enums.values(Range)) |r| {
                ButtonCtx(showRange, .{r})
                    .attribute("aria-pressed", if (r == shown_range) "true" else "false")
                    .pointer()
                    .background(.transparent)
                    .padding(.all(0))
                    .children({
                    Text(Vapor.fmtln("[{s}]", .{@tagName(r)}))
                        .fontFamily(mono)
                        .font(15, 300, if (r == shown_range) .palette(.text_color) else Theme.text_secondary)
                        .end();
                });
            }
        });
        Collecting();
        Box()
            .width(.percent(100))
            .wrap(.wrap)
            .spacing(8)
            .children({
            Panel("Transactions", latestValue(commits, perSecond), &transactions_plot, .broadcast);
            Panel("Rows read", latestValue(rowsRead, perSecond), &rows_read_plot, .database);
            Panel("Rows written", latestValue(rowsWritten, perSecond), &rows_written_plot, .pencil);
            Panel("Rollbacks", latestValue(rollbacks, perSecond), &rollbacks_plot, .bug);
        });
    });
}

/// While the charts wait for their first minute: how long, once. The
/// figures above each show the latest sample meanwhile.
fn Collecting() void {
    if (!history.loaded or !collecting()) return;
    const left = (first_samples - history.samples.len) * sample_seconds;
    Box()
        .layout(.left_center)
        .spacing(8)
        .attribute("role", "status")
        .children({
        Box().width(.px(6)).height(.px(6)).background(accent).end();
        Text(Vapor.fmtln("Collecting samples, one every {d} seconds; the charts begin in about {d} s.", .{ sample_seconds, left }))
            .font(13, 300, Theme.text_muted)
            .end();
    });
}

fn Panel(title: []const u8, value: []const u8, plot: *Plot, icon: Vapor.IconTokens) void {
    Stack()
        .inlineStyle("flex: 1 1 240px; min-width: 0;", .{})
        .padding(.all(16))
        .radius(.all(12))
        .spacing(12)
        .border(.sharp(.all(1), .palette(.text_color)))
        .borderStyle(.dashed)
        .children({
        Box()
            .layout(.left_center)
            .spacing(8)
            .children({
            Icon(icon)
                .height(.px(32))
                .width(.px(32))
                .layout(.center)
                .background(.hex("#1C1917"))
                .font(14, 300, .white)
                .end();
            Text(title)
                .font(14, 300, Theme.text)
                .end();
        });
        Text(value)
            .fontFamily(mono)
            .font(22, 100, Theme.text)
            .end();
        Stack()
            .width(.percent(100))
            .layout(.center)
            .children({
            plot.chart.render();
            Box()
                .width(.percent(100))
                .layout(.x_between_center)
                .children({
                Vapor.Code(windowLabel()).font(12, 300, Theme.text_muted).end();
                Vapor.Code("now").font(12, 300, Theme.text_muted).end();
            });
        });
    });
}

pub fn Heading(title: []const u8) void {
    Text(title)
        .fontFamily("Bruno Ace")
        .font(28, 300, .palette(.text_color))
        .border(.bottom(1, .palette(.border_color_light)))
        .end();
}

/// Rows by operation, big; the four small charts beneath.
fn Metrics() void {
    Stack()
        .width(.percent(100))
        .spacing(24)
        .children({
        Heading("Metrics");
        // The big one first, open, its legend to the right.
        Stack()
            .width(.percent(100))
            .spacing(2)
            .children({
            Text("Rows by operation").font(18, 300, .palette(.text_color)).end();
            Text("Per second. Click a name to hide it.").font(13, 300, Theme.text_muted).end();
            operations_plot.chart.render();
        });
        // The small ones beneath, four to a row and fewer on a narrower
        // screen; each under a rule, as the totals are.
        Box()
            .width(.percent(100))
            .wrap(.wrap)
            .spacing(24)
            .responsive(.mobile, .{ .spacing = 16 })
            .children({
            const latest = history.latest();
            SmallChart("Cache hits", "Reads served from memory", if (latest) |s|
                (if (s.cache_hit_ratio) |r| Vapor.fmtln("{d:.1}%", .{r * 100}) else "no reads")
            else
                "–", &cache_plot);
            SmallChart("Active sessions", "Running a statement", latestValue(active, whole), &active_plot);
            SmallChart("Temp files", "Spilled to disk by sorts and hashes", latestValue(tempBytes, bytesPerSecond), &temp_plot);
            SmallChart("Waiting locks", if (latest) |s|
                Vapor.fmtln("On another session; {d} deadlocks in the last {s}", .{ s.deadlocks, shortAgo(history.interval) })
            else
                "On another session", latestValue(waitingLocks, whole), &locks_plot);
        });
    });
}

/// A small chart, open: a rule above, its name, its latest value as the
/// totals show theirs, what it counts, then the hour.
fn SmallChart(title: []const u8, sub_title: []const u8, value: []const u8, plot: *Plot) void {
    Stack()
        .inlineStyle("flex: 1 1 240px; min-width: 0;", .{})
        .border(.sharp(.{ .top = 1 }, .palette(.border_color_light)))
        .padding(.{ .top = 14 })
        .spacing(4)
        .children({
        Text(title).font(13, 300, Theme.text_muted).end();
        Text(value).fontFamily(mono).font(22, 300, .palette(.text_color)).end();
        Text(sub_title).font(12, 300, Theme.text_muted).inlineStyle("min-height: 2.4em;", .{}).end();
        plot.chart.render();
    });
}

/// Where the database's time went: the four statements that took the
/// most of it, as panels like the activity's above. Each: its rank and a
/// short name, its share of the time, its SQL, what the time is made of,
/// what that says to do, and its plan a press away. The Queries page has
/// the rest, and the longer advice.
fn SlowQueries() void {
    Stack()
        .width(.percent(100))
        .spacing(16)
        .children({
        SectionHead("Where the time goes", "The statements that took the most of the database's time since the statistics were reset, and what that says to do.", .{ .url = "/queries", .label = "All queries" });
        switch (queries.state) {
            .loading => Text("Loading…").font(14, 300, Theme.text_secondary).end(),
            .failed => |f| if (std.mem.eql(u8, f.code, "42P01"))
                Problem("pg_stat_statements is not installed. Add it to shared_preload_libraries, restart Postgres, and run CREATE EXTENSION pg_stat_statements.")
            else
                Problem(f.message),
            .ready => |a| if (a.rows.len == 0)
                Text("Nothing here yet.").font(14, 300, Theme.text_secondary).end()
            else
                Box()
                    .width(.percent(100))
                    .wrap(.wrap)
                    .spacing(8)
                    .children({
                    for (a.rows[0..@min(a.rows.len, 4)], 1..) |row, rank| TimeTaker(a, row, rank);
                }),
        }
    });
}

/// "UPDATE orders", "SELECT order_items", "SELECT pg_sleep($1)": the verb
/// and the table it acts on, else the statement's start.
fn shortName(sql: []const u8) []const u8 {
    const s = std.mem.trim(u8, sql, " \t\r\n");
    const verb_end = std.mem.indexOfAny(u8, s, " \t\r\n") orelse return clip(s);
    const verb = s[0..verb_end];
    const after: ?[]const u8 = if (std.ascii.eqlIgnoreCase(verb, "UPDATE"))
        s[verb_end..]
    else if (std.ascii.indexOfIgnoreCase(s, if (std.ascii.eqlIgnoreCase(verb, "INSERT")) " INTO " else " FROM ")) |at|
        s[at + 6 ..]
    else
        null;
    const rest = std.mem.trimStart(u8, after orelse return clip(s), " \t\r\n");
    const name = rest[0 .. std.mem.indexOfAny(u8, rest, " \t\r\n(,;") orelse rest.len];
    if (name.len == 0) return clip(s);
    return Vapor.fmtln("{s} {s}", .{ verb, name });
}

fn clip(s: []const u8) []const u8 {
    const line = s[0 .. std.mem.indexOfScalar(u8, s, '\n') orelse s.len];
    return if (line.len <= 28) line else Vapor.fmtln("{s}…", .{line[0..27]});
}

fn TimeTaker(a: Answer, row: []const std.json.Value, rank: usize) void {
    const sql = text(a.get(row, "query"));
    const share = float(a.get(row, "percent_of_time")) orelse 0;
    const mean = float(a.get(row, "mean_ms")) orelse 0;
    const calls = int(a.get(row, "calls")) orelse 0;
    const v = Queries.verdict(mean, calls, int(a.get(row, "bytes_per_call")) orelse 0);
    Stack()
        .inlineStyle("flex: 1 1 240px; min-width: 0;", .{})
        .padding(.all(16))
        .spacing(12)
        .border(.sharp(.all(1), .palette(.text_color)))
        .borderStyle(.dashed)
        .children({
        Box()
            .width(.percent(100))
            .layout(.left_center)
            .spacing(8)
            .children({
            Box()
                .height(.px(32))
                .width(.px(32))
                .layout(.center)
                .background(.hex("#1C1917"))
                .inlineStyle("flex-shrink: 0;", .{})
                .children({
                Text(Vapor.fmtln("{d}", .{rank})).fontFamily(mono).font(14, 300, .white).end();
            });
            Text(shortName(sql))
                .font(14, 300, Theme.text)
                .inlineStyle("min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap;", .{})
                .end();
        });
        Stack()
            .spacing(2)
            .children({
            Text(if (share < 0.1) "<0.1%" else Vapor.fmtln("{d:.1}%", .{share}))
                .fontFamily(mono)
                .font(22, 100, Theme.text)
                .end();
            Text("of the time").font(12, 300, Theme.text_muted).end();
        });
        // Three lines of it, the same height in every panel.
        Text(sql)
            .fontFamily(mono)
            .font(12, 300, Theme.text_muted)
            .inlineStyle("height: 4.5em; line-height: 1.5; display: -webkit-box; -webkit-line-clamp: 3; -webkit-box-orient: vertical; overflow: hidden; overflow-wrap: anywhere;", .{})
            .end();
        Stack()
            .width(.percent(100))
            .spacing(6)
            .children({
            Box()
                .width(.percent(100))
                .height(.px(6))
                .background(.palette(.highlight_color))
                .children({
                Box()
                    .height(.percent(100))
                    .background(.palette(.chart_1))
                    .inlineStyle("width: {d:.1}%;", .{@min(share, 100)})
                    .end();
            });
            Box()
                .width(.percent(100))
                .layout(.x_between_center)
                .children({
                Vapor.Code(Vapor.fmtln("{s} × {s}", .{ Queries.ms(mean), count(calls) })).font(12, 300, Theme.text_muted).end();
                Vapor.Code(Queries.ms(float(a.get(row, "total_ms")))).font(12, 300, Theme.text_muted).end();
            });
        });
        Box()
            .width(.percent(100))
            .layout(.x_between_center)
            .spacing(8)
            .inlineStyle("margin-top: auto;", .{})
            .children({
            Text(if (v) |verdict| verdict.short() else "Nothing stands out")
                .font(12, 300, if (v != null) Theme.text else Theme.text_muted)
                .inlineStyle("min-width: 0;", .{})
                .end();
            ButtonCtx(Queries.openExplain, .{ sql, int(a.get(row, "server_version_num")) orelse 0 })
                .ariaLabel(Vapor.fmtln("Explain statement {d}", .{rank}))
                .layout(.center)
                .spacing(6)
                .padding(.xy(10, 6))
                .pointer()
                .background(.transparent)
                .border(.thin(.palette(.border_color_light)))
                .textColor(.palette(.text_color))
                .hover(.{ .background = .palette(.text_color), .text_color = .palette(.background) })
                .inlineStyle("flex-shrink: 0;", .{})
                .children({
                Icon(.diagram_3).font(13, 400, null).end();
                Text("Explain").font(13, 300, null).end();
            });
        });
    });
}

fn SessionsNow() void {
    SectionTable("Sessions", "Running on this database now, the longest first.", .{ .url = "/sessions", .label = "All sessions" }, &activity, Sessions);
}

fn Upkeep() void {
    SectionTable("Tables", "Rows, scans, vacuums and analyzes; the largest first.", null, &tables, TableUpkeep);
}

pub const More = struct { url: []const u8, label: []const u8 };

/// How each section below the activity opens: its heading, and the page
/// with all of it when there is one, on a line; what it shows beneath.
pub fn SectionHead(title: []const u8, description: []const u8, more: ?More) void {
    Stack()
        .width(.percent(100))
        .spacing(8)
        .children({
        Row()
            .width(.percent(100))
            .layout(.x_between_center)
            .wrap(.wrap)
            .spacing(12)
            .children({
            Heading(title);
            if (more) |m| Vapor.Link(.{ .url = m.url })
                .layout(.left_center)
                .spacing(6)
                .children({
                Text(m.label).font(14, 300, .palette(.text_color)).end();
                Icon(.arrow_right).font(14, 300, .palette(.text_color)).end();
            });
        });
        Text(description).font(14, 300, Theme.text_muted).end();
    });
}

fn SectionTable(title: []const u8, description: []const u8, more: ?More, section: *Section, comptime body: fn (Answer) void) void {
    Stack()
        .width(.percent(100))
        .spacing(16)
        .children({
        SectionHead(title, description, more);
        switch (section.state) {
            .loading => Text("Loading…").font(14, 300, Theme.text_secondary).end(),
            .failed => |f| Problem(f.message),
            .ready => |answer| if (answer.rows.len == 0)
                Text("Nothing here yet.").font(14, 300, Theme.text_secondary).end()
            else
                body(answer),
        }
    });
}

pub fn Problem(message: []const u8) void {
    Row()
        .spacing(8)
        .layout(.left_center)
        .children({
        Icon(.exclamation_circle).font(14, 400, Theme.warning).end();
        Text(message).font(14, 300, .palette(.text_color)).end();
    });
}

/// The narrowest a column of width 0 (the rest of the row) gets.
const flexible_min = 160;
const cell_gap = 12;
const fixed_cell = "white-space: nowrap; overflow: hidden; text-overflow: ellipsis; flex-shrink: 0;";
const flexible_cell = std.fmt.comptimePrint("white-space: nowrap; overflow: hidden; text-overflow: ellipsis; min-width: {d}px;", .{flexible_min});
const row_padding = 8;

/// A table, open as the charts are: its names small above a rule, a
/// hairline under each row; it scrolls sideways on a narrow screen. A width of 0 takes the space left, and at least
/// `flexible_min`.
pub fn Grid(
    comptime headers: []const []const u8,
    comptime widths: []const f32,
    answer: Answer,
    comptime cell: fn (Answer, []const std.json.Value, usize) []const u8,
) void {
    Box()
        .width(.percent(100))
        .scroll(.scrollX())
        .children({
        Stack()
            .width(.percent(100))
            // `.minWidth` would replace the width: they share one slot.
            .inlineStyle(comptime std.fmt.comptimePrint("min-width: {d}px;", .{minWidth(widths)}), .{})
            .children({
            GridRow(headers, widths, true);
            for (answer.rows) |row| {
                var values: [headers.len][]const u8 = undefined;
                for (&values, 0..) |*v, i| v.* = cell(answer, row, i);
                GridRow(&values, widths, false);
            }
        });
    });
}

fn minWidth(comptime widths: []const f32) f32 {
    var total: f32 = 2 * row_padding + cell_gap * @as(f32, @floatFromInt(widths.len - 1));
    for (widths) |w| total += if (w == 0) flexible_min else w;
    return total;
}

fn GridRow(values: []const []const u8, widths: []const f32, header: bool) void {
    Row()
        .width(.percent(100))
        .padding(.xy(row_padding, if (header) 6 else 10))
        .spacing(cell_gap)
        .layout(.left_center)
        .border(.bottom(1, if (header) .palette(.text_color) else .palette(.border_color_light)))
        .children({
        for (values, widths) |value, w| {
            const cell = Text(value)
                .width(if (w == 0) .grow else .px(w))
                .fontFamily(if (header) "Barlow" else mono)
                .font(13, 300, if (header) Theme.text_muted else .palette(.text_color));
            const styled = if (w == 0) cell.inlineStyle(flexible_cell, .{}) else cell.inlineStyle(fixed_cell, .{});
            styled.end();
        }
    });
}

fn Sessions(answer: Answer) void {
    Grid(
        &.{ "PID", "User", "Application", "State", "Waiting on", "For", "Query" },
        &.{ 64, 110, 120, 140, 110, 72, 0 },
        answer,
        struct {
            fn cell(a: Answer, row: []const std.json.Value, i: usize) []const u8 {
                return switch (i) {
                    0 => count(int(a.get(row, "pid"))),
                    1 => text(a.get(row, "user_name")),
                    2 => text(a.get(row, "application_name")),
                    3 => text(a.get(row, "state")),
                    4 => text(a.get(row, "wait_event")),
                    5 => duration(float(a.get(row, "seconds"))),
                    else => text(a.get(row, "query")),
                };
            }
        }.cell,
    );
}

fn TableUpkeep(answer: Answer) void {
    Grid(
        // Postgres's counts, kept as it works, not counted: exact counts
        // would read every table on each refresh.
        &.{ "Table", "Rows (est.)", "Dead rows", "Seq scans", "Index scans", "Size", "Vacuumed", "Analyzed" },
        &.{ 0, 90, 90, 90, 90, 90, 110, 110 },
        answer,
        struct {
            fn cell(a: Answer, row: []const std.json.Value, i: usize) []const u8 {
                return switch (i) {
                    0 => Vapor.fmtln("{s}.{s}", .{ text(a.get(row, "schema")), text(a.get(row, "table_name")) }),
                    1 => count(int(a.get(row, "live_rows"))),
                    2 => count(int(a.get(row, "dead_rows"))),
                    3 => count(int(a.get(row, "seq_scan"))),
                    4 => count(int(a.get(row, "idx_scan"))),
                    5 => bytes(int(a.get(row, "total_size"))),
                    6 => ago(int(a.get(row, "seconds_since_vacuum"))),
                    else => ago(int(a.get(row, "seconds_since_analyze"))),
                };
            }
        }.cell,
    );
}
