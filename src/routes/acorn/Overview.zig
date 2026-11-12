//! `/`: the database at a glance, from Postgres's own statistics
//! (`GET /stats/*`). Its name and vitals up top, the last hour of its
//! activity in charts (`/stats/history`, which the backend samples), the
//! sessions running now, the slowest statements and each table's upkeep.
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

pub const Theme = Shell.Theme;

const refresh_ms = 5000;
const mono = "IBM Plex Mono,monospace";
/// Where the name given to this project is kept, in this browser.
const name_key = "ryven.project_name";

const State = union(enum) {
    loading,
    ready: Answer,
    /// `code` is Postgres's error code, or empty when the backend did not
    /// answer at all.
    failed: struct { code: []const u8, message: []const u8 },
};

/// One of the `/stats` answers, as it last came back.
const Section = struct {
    path: []const u8,
    /// Holds `state`; reset for each answer.
    arena: std.heap.ArenaAllocator = undefined,
    state: State = .loading,

    fn take(result: Vapor.Fetch.Result, section: *Section) void {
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
const Answer = struct {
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

    fn get(answer: Answer, row: []const std.json.Value, name: []const u8) std.json.Value {
        for (answer.columns, 0..) |column, i| {
            if (std.mem.eql(u8, column, name)) return row[i];
        }
        return .null;
    }
};

fn int(value: std.json.Value) ?i64 {
    return switch (value) {
        .integer => |i| i,
        .float => |f| @intFromFloat(f),
        .number_string, .string => |s| std.fmt.parseInt(i64, s, 10) catch null,
        else => null,
    };
}

fn float(value: std.json.Value) ?f64 {
    return switch (value) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .number_string, .string => |s| std.fmt.parseFloat(f64, s) catch null,
        else => null,
    };
}

fn text(value: std.json.Value) []const u8 {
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

// ── The last hour ───────────────────────────────────────────────────────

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
    /// The newest sample the charts were drawn from, so an answer with
    /// nothing new draws nothing.
    var drawn: ?Sample = null;

    fn take(result: Vapor.Fetch.Result) void {
        const body = switch (result) {
            .ok => |resp| resp.body,
            .err => return,
        };
        _ = arena.reset(.retain_capacity);
        const Parsed = struct { samples: []const Sample = &.{} };
        const parsed = std.json.parseFromSliceLeaky(Parsed, arena.allocator(), body, .{ .ignore_unknown_fields = true }) catch {
            samples = &.{};
            return;
        };
        samples = parsed.samples;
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
var connections_plot: Plot = .{};
var rows_read_plot: Plot = .{};
var rollbacks_plot: Plot = .{};
var cache_plot: Plot = .{};
var active_plot: Plot = .{};
var temp_plot: Plot = .{};
var locks_plot: Plot = .{};
var operations_plot: Plot = .{};
const plots = [_]*Plot{ &transactions_plot, &connections_plot, &rows_read_plot, &rollbacks_plot, &cache_plot, &active_plot, &temp_plot, &locks_plot, &operations_plot };

/// The bar charts show the window in this many bars.
const buckets = 30;

/// The minutes the charts span: the hour once the backend has sampled
/// that long, until then from its first sample, and at least 10.
fn windowMinutes() i64 {
    const oldest = if (history.samples.len > 0) history.samples[0].seconds_ago else 0;
    return std.math.clamp(@divFloor(oldest + 59, 60), 10, 60);
}

fn bucketSeconds() i64 {
    return @divTrunc(windowMinutes() * 60, buckets);
}

const bar_color: Vapor.Types.Color = .transparentize(.palette(.text_color), 0.1);
const empty_text = "Collecting samples, one every 10 seconds";

/// What a chart shows of a sample.
const Measure = *const fn (Sample) ?f64;

fn commits(s: Sample) ?f64 {
    return s.commits_per_second;
}
fn rollbacks(s: Sample) ?f64 {
    return s.rollbacks_per_second;
}
fn connections(s: Sample) ?f64 {
    return @floatFromInt(s.connections);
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
fn rowsDeleted(s: Sample) ?f64 {
    return s.rows_deleted_per_second;
}

fn drawCharts() void {
    drawBars(&transactions_plot, "Commits", commits, perSecond);
    drawBars(&connections_plot, "Connections", connections, whole);
    drawBars(&rows_read_plot, "Rows read", rowsRead, perSecond);
    drawBars(&rollbacks_plot, "Rollbacks", rollbacks, perSecond);
    drawLines(&cache_plot, &.{.{ .name = "Cache hits", .color = .hex("#0062d1"), .of = cacheHits }}, percent, false);
    drawLines(&active_plot, &.{.{ .name = "Active", .color = .hex("#0062d1"), .of = active }}, whole, false);
    drawLines(&temp_plot, &.{.{ .name = "Temp files", .color = .hex("#ff990a"), .of = tempBytes }}, bytesPerSecond, false);
    drawLines(&locks_plot, &.{.{ .name = "Waiting", .color = .hex("#ff990a"), .of = waitingLocks }}, whole, false);
    drawLines(&operations_plot, &.{
        .{ .name = "Read", .color = .hex("#222160"), .of = rowsRead },
        .{ .name = "Inserted", .color = .hex("#10b981"), .of = rowsInserted },
        .{ .name = "Updated", .color = .hex("#3344FF"), .of = rowsUpdated },
        .{ .name = "Deleted", .color = .hex("#ff990a"), .of = rowsDeleted },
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
    const points: []Chart.Point = if (history.samples.len == 0) &.{} else arena.alloc(Chart.Point, buckets) catch return;
    for (points, 0..) |*p, i| p.* = .{
        .x = @floatFromInt(i + 1),
        .y = if (counts[i] == 0) 0 else sums[i] / @as(f64, @floatFromInt(counts[i])),
    };
    const chart = plot.chartFor(.{
        .height = 160,
        .width = 280,
        .margin = .{ .top = 20, .bottom = 0, .left = 0, .right = 0 },
        .empty_text = empty_text,
        .zoom = .none,
    });
    chart.addSeries(.bar, name, points, .{
        .color = bar_color,
        .hovered_color = .palette(.tint),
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
        .height = if (big) 320 else 160,
        .width = 600,
        .show_line = true,
        .show_bottom_line = !big,
        .margin = .{ .top = if (big) 20 else 8, .bottom = if (big) 28 else 0, .left = 64, .right = 8 },
        .empty_text = empty_text,
        .tooltip_total = false,
    });
    var top: f64 = 0;
    for (specs) |spec| {
        var points: std.ArrayList(Chart.Point) = .empty;
        for (history.samples) |s| {
            const y = spec.of(s) orelse continue;
            top = @max(top, y);
            points.append(arena, .{ .x = -@as(f64, @floatFromInt(s.seconds_ago)) / 60, .y = y }) catch return;
        }
        chart.addSeries(.line, spec.name, points.items, .{
            .color = spec.color,
            .show_dots = false,
            .stroke_width = 2,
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
    if (big) chart.legend(.{ .position = .top_right, .direction = .row, .text_color = .palette(.text_color) });
    chart.build() catch {};
}

// ── Formatting ──────────────────────────────────────────────────────────

fn bytes(n: ?i64) []const u8 {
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
fn duration(seconds: ?f64) []const u8 {
    const s = seconds orelse return "–";
    if (s < 60) return Vapor.fmtln("{d:.1}s", .{s});
    const whole_seconds: u64 = @intFromFloat(s);
    if (whole_seconds < 3600) return Vapor.fmtln("{d}m", .{whole_seconds / 60});
    if (whole_seconds < 86400) return Vapor.fmtln("{d}h {d}m", .{ whole_seconds / 3600, whole_seconds % 3600 / 60 });
    return Vapor.fmtln("{d}d {d}h", .{ whole_seconds / 86400, whole_seconds % 86400 / 3600 });
}

fn ago(seconds: ?i64) []const u8 {
    const s = seconds orelse return "never";
    return Vapor.fmtln("{s} ago", .{duration(@floatFromInt(s))});
}

/// "1 table", "3 tables".
fn plural(n: ?i64, comptime noun: []const u8) []const u8 {
    return Vapor.fmtln("{s} " ++ noun ++ "{s}", .{ count(n), if (n == 1) "" else "s" });
}

fn count(n: ?i64) []const u8 {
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
    return std.fmt.bufPrint(buf, "{d} min ago", .{minutes}) catch "";
}

/// The `x`th bucket of `drawBars`, 1 the oldest.
fn bucketAgo(value: f64, buf: []u8) []const u8 {
    const bucket: i64 = @intFromFloat(@round(value));
    const newest = (buckets - bucket) * bucketSeconds();
    return std.fmt.bufPrint(buf, "{s}–{s} ago", .{ shortAgo(newest), shortAgo(newest + bucketSeconds()) }) catch "";
}

/// "40s", "6m", in static memory: for the bucket labels only.
fn shortAgo(seconds: i64) []const u8 {
    const S = struct {
        var bufs: [2][16]u8 = undefined;
        var next: u1 = 0;
    };
    S.next +%= 1;
    const buf = &S.bufs[S.next];
    if (seconds < 60) return std.fmt.bufPrint(buf, "{d}s", .{seconds}) catch "";
    return std.fmt.bufPrint(buf, "{d}m", .{@divFloor(seconds, 60)}) catch "";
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
var connection_arena: std.heap.ArenaAllocator = undefined;

pub fn init() void {
    for (sections) |section| section.arena = .init(Vapor.lib.allocator_global);
    history.arena = .init(Vapor.lib.allocator_global);
    connection_arena = .init(Vapor.lib.allocator_global);
    for (plots) |plot| plot.init();
    drawCharts();
    project_name = Vapor.load([]const u8, name_key) orelse "";
    Vapor.Page(.{ .route = "/" }, render, null);
}

fn mount() void {
    open = true;
    if (connection.len == 0) {
        Vapor.fetch(backend.url("/stats/connection"), .{
            .method = .GET,
            .use_credentials = true,
        }).handle(takeConnection, .{});
    }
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
    Vapor.fetch(backend.url("/stats/history"), .{
        .method = .GET,
        .use_credentials = true,
    }).handle(history.take, .{});
    Vapor.timeout("overview-refresh", refresh_ms, tick, .{});
}

fn tick() void {
    if (open) refresh();
}

fn takeConnection(result: Vapor.Fetch.Result) void {
    const body = switch (result) {
        .ok => |resp| resp.body,
        .err => return,
    };
    _ = connection_arena.reset(.retain_capacity);
    const Parsed = struct { url: []const u8 = "" };
    const parsed = std.json.parseFromSliceLeaky(Parsed, connection_arena.allocator(), body, .{ .ignore_unknown_fields = true }) catch return;
    connection = parsed.url;
}

// ── The project's name ──────────────────────────────────────────────────

/// What this browser calls the project; empty for the database's name.
var project_name: []const u8 = "";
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
    const name = databaseName();
    return if (name.len > 0) name else "ryven";
}

fn startRenaming() void {
    name_draft = shownName();
    renaming = true;
}

/// An empty name goes back to the database's.
fn saveName() void {
    const name = std.mem.trim(u8, name_draft, " \t\r\n");
    project_name = Vapor.persist.dupe(name);
    Vapor.store(name_key, project_name);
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
        Activity();
        Metrics();
        Operations();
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
                Tooltip.create(.{
                    .position = .bottom_left,
                    .stroke_color = .transparent,
                    .background = .transparent,
                    .border = .none,
                }).Trigger(ConnectionTrigger, .{})
                    .Component(Keys, .{})
                    .end();
            });
            Vitals();
        });

        Stack()
            .inlineStyle("flex: 1 1 320px; min-height: 240px;", .{})
            .layout(.center)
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

fn Vitals() void {
    switch (database.state) {
        .loading => Text("Loading…").font(16, 300, Theme.text_secondary).end(),
        .failed => |f| Problem(f.message),
        .ready => |a| {
            if (a.rows.len == 0) return Problem("Postgres has no statistics for this database.");
            const row = a.rows[0];
            const hit = float(a.get(row, "cache_hit_ratio"));
            Box().wrap(.wrap).width(.percent(100)).spacing(32).children({
                StatusBox(.activity, "Status", Vapor.fmtln("Up {s}", .{duration(float(a.get(row, "uptime_seconds")))}));
                StatusBox(.database, "Size", bytes(int(a.get(row, "size_bytes"))));
                StatusBox(.people, "Connections", Vapor.fmtln("{s} / {s}", .{ count(int(a.get(row, "connections"))), count(int(a.get(row, "max_connections"))) }));
                StatusBox(.lightning_charge, "Cache hits", if (hit) |h| Vapor.fmtln("{d:.1}%", .{h * 100}) else "–");
            });
        },
    }
}

fn StatusBox(icon: Vapor.IconTokens, title: []const u8, value: []const u8) void {
    Box()
        .layout(.left_center)
        .inlineStyle("flex: 1 1 200px;", .{})
        .spacing(16)
        .items(.{
        Box()
            .duration(100)
            .hover(.{
                .new_shadow = Vapor.Types.NewShadow.init().drop(8, 8, 0, .palette(.tint)),
                .border = .thin(.palette(.tint)),
                .text_color = .palette(.tint),
                .transform = .translate(-4, -4, .px),
            })
            .shadow(.card(.palette(.text_color)))
            .size(.squarePx(72)).layout(.center).border(.thin(.palette(.text_color))).items(.{
            Icon(icon).font(24, 300, null),
        }),
        Stack().items(.{
            Text(title).font(16, 300, .palette(.tint)),
            Text(value).fontFamily(mono).font(18, 300, .palette(.text_color)),
        }),
    });
}

/// The card on the dotted field: the server and its version.
fn Server() void {
    var version: []const u8 = "PostgreSQL";
    var tables_line: []const u8 = "";
    switch (database.state) {
        .ready => |a| if (a.rows.len > 0) {
            // "17.11 (Debian 17.11-1.pgdg13+2)": the number is enough.
            const full = text(a.get(a.rows[0], "version"));
            version = Vapor.fmtln("PostgreSQL {s}", .{full[0 .. std.mem.indexOfScalar(u8, full, ' ') orelse full.len]});
            tables_line = plural(int(a.get(a.rows[0], "tables")), "table");
        },
        else => {},
    }
    Stack()
        .layout(.left_center)
        .background(.palette(.background))
        .border(.thin(.palette(.border_color_light)))
        .width(.percent(60))
        .padding(.all(16))
        .shadow(Vapor.Types.NewShadow.init()
            .inset(0, -2, .transparentize(.black, 0.3))
            .drop(0, 1, 3, .transparentize(.black, 0.1)))
        .spacing(8)
        .children({
        Box()
            .layout(.x_between_center)
            .width(.percent(100))
            .spacing(12)
            .items(.{
            Icon(.geo).font(24, 300, .palette(.text_color)),
            Text(serverAddress()).font(16, 300, .palette(.text_color)),
        });
        Text(version).font(18, 300, .palette(.text_color)).end();
        Text(tables_line).font(14, 300, Theme.text_muted).end();
    });
}

/// "127.0.0.1:5432", from the connection.
fn serverAddress() []const u8 {
    const scheme_end = std.mem.indexOf(u8, connection, "://") orelse return "–";
    const after_scheme = connection[scheme_end + 3 ..];
    const after_user = if (std.mem.indexOfScalar(u8, after_scheme, '@')) |i| after_scheme[i + 1 ..] else after_scheme;
    const end = std.mem.indexOfScalar(u8, after_user, '/') orelse after_user.len;
    return after_user[0..end];
}

/// The four bar charts: the hour at a glance.
fn Activity() void {
    Box()
        .width(.percent(100))
        .wrap(.wrap)
        .spacing(8)
        .children({
        Panel("Transactions", latestValue(commits, perSecond), &transactions_plot, .broadcast);
        Panel("Connections", latestValue(connections, whole), &connections_plot, .activity);
        Panel("Rows read", latestValue(rowsRead, perSecond), &rows_read_plot, .database);
        Panel("Rollbacks", latestValue(rollbacks, perSecond), &rollbacks_plot, .bug);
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
                Vapor.Code(if (windowMinutes() == 60) "1 hour ago" else Vapor.fmtln("{d} min ago", .{windowMinutes()})).font(12, 300, Theme.text_muted).end();
                Vapor.Code("now").font(12, 300, Theme.text_muted).end();
            });
        });
    });
}

fn Heading(title: []const u8) void {
    Text(title)
        .fontFamily("Bruno Ace")
        .font(28, 300, .palette(.text_color))
        .border(.bottom(1, .palette(.border_color_light)))
        .end();
}

/// The line charts, two to a row, and the sessions running now.
fn Metrics() void {
    Stack()
        .width(.percent(100))
        .spacing(16)
        .children({
        Heading("Metrics");
        Box()
            .width(.percent(100))
            .wrap(.wrap)
            .spacing(16)
            .children({
            const latest = history.latest();
            ChartPanel("Cache hits", "Reads served from memory", if (latest) |s|
                (if (s.cache_hit_ratio) |r| Vapor.fmtln("{d:.1}%", .{r * 100}) else "no reads")
            else
                "–", &cache_plot);
            ChartPanel("Active sessions", "Running a statement", latestValue(active, whole), &active_plot);
            ChartPanel("Temp files", "Spilled to disk by sorts and hashes", latestValue(tempBytes, bytesPerSecond), &temp_plot);
            ChartPanel("Waiting locks", if (latest) |s|
                Vapor.fmtln("Sessions waiting for another; {d} deadlocks in the last 10 seconds", .{s.deadlocks})
            else
                "Sessions waiting for another", latestValue(waitingLocks, whole), &locks_plot);
        });
        SectionTable("Sessions", "On this database, the longest running first.", &activity, Sessions);
    });
}

fn ChartPanel(title: []const u8, sub_title: []const u8, value: []const u8, plot: *Plot) void {
    Stack()
        // Two to a row, one on a narrow screen.
        .inlineStyle("flex: 1 1 calc(50% - 16px); min-width: min(100%, 360px);", .{})
        .layout(.left_center)
        .border(.thin(.palette(.text_color)))
        .borderStyle(.dashed)
        .padding(.all(16))
        .spacing(2)
        .children({
        Text(title).font(20, 600, .palette(.text_color)).end();
        Text(sub_title).font(14, 300, .palette(.text_color)).end();
        Text(value).fontFamily(mono).font(14, 600, .palette(.text_color)).end();
        plot.chart.render();
    });
}

/// Rows by operation over the hour, and the slowest statements.
fn Operations() void {
    Stack()
        .width(.percent(100))
        .spacing(32)
        .children({
        Stack()
            .layout(.left_center)
            .width(.percent(100))
            .spacing(2)
            .children({
            Text("ROWS by Operation")
                .font(22, 300, Theme.text)
                .end();
            Text("Per second. Click a name to hide it.").font(14, 300, Theme.text_muted).end();
            operations_plot.chart.render();
        });
        SlowQueries();
    });
}

fn SlowQueries() void {
    Stack()
        .width(.percent(100))
        .spacing(16)
        .layout(.top_left)
        .children({
        Text("Slowest Statements")
            .font(16, 300, .palette(.text_color))
            .end();
        switch (queries.state) {
            .loading => Text("Loading…").font(14, 300, Theme.text_secondary).end(),
            .failed => |f| if (std.mem.eql(u8, f.code, "42P01"))
                Problem("pg_stat_statements is not installed. Add it to shared_preload_libraries, restart Postgres, and run CREATE EXTENSION pg_stat_statements.")
            else
                Problem(f.message),
            .ready => |a| if (a.rows.len == 0)
                Text("Nothing here yet.").font(14, 300, Theme.text_secondary).end()
            else
                StatementList(a),
        }
    });
}

/// The statements as cards, the most time in all first; mean time and
/// calls beside each.
fn StatementList(a: Answer) void {
    Stack()
        .width(.percent(100))
        .pos(.relative)
        .children({
        Stack()
            .width(.percent(100))
            .height(.px(420))
            .padding(.{ .top = 12, .bottom = 48, .left = 8, .right = 8 })
            .spacing(8)
            .scroll(.scrollY())
            .children({
            for (a.rows) |row| {
                Box()
                    .width(.percent(100))
                    .padding(.xy(12, 10))
                    .border(.thin(.palette(.text_color)))
                    .duration(100)
                    .hover(.{
                        .transform = .translate(-4, -4, .px),
                        .shadow = .card(.palette(.text_color)),
                    })
                    .layout(.left_center)
                    .spacing(12)
                    .items(.{
                    Icon(.sign_turn_slight_right)
                        .fontSize(16),
                    Text(text(a.get(row, "query")))
                        .width(.grow)
                        .inlineStyle("min-width: 0;", .{})
                        .ellipsis(.dot)
                        .font(14, 300, null),
                    Text(Vapor.fmtln("{d:.2} ms × {s}", .{ float(a.get(row, "mean_ms")) orelse 0, count(int(a.get(row, "calls"))) }))
                        .inlineStyle("white-space: nowrap; flex-shrink: 0;", .{})
                        .fontFamily(mono)
                        .font(13, 300, Theme.text_muted),
                });
            }
        });
        // The list fades out at the bottom.
        Box()
            .pos(.bl(.px(0), .px(0), .absolute))
            .width(.percent(100))
            .height(.px(72))
            .layer(.gradient(.linear, .to_bottom, &.{ .transparent, .palette(.background) }))
            .inlineStyle("pointer-events: none;", .{})
            .children({});
    });
}

fn Upkeep() void {
    Stack()
        .width(.percent(100))
        .spacing(16)
        .children({
        Heading("Tables");
        SectionTable("Upkeep", "Rows, scans, vacuums and analyzes; the largest first.", &tables, TableUpkeep);
    });
}

fn SectionTable(title: []const u8, description: []const u8, section: *Section, comptime body: fn (Answer) void) void {
    Stack()
        .width(.percent(100))
        .spacing(8)
        .children({
        Text(title).font(18, 300, .palette(.text_color)).end();
        Text(description).font(14, 300, Theme.text_muted).end();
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

fn Problem(message: []const u8) void {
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

/// A table under a solid header bar, that scrolls sideways on a narrow
/// screen. A width of 0 takes the space left, and at least
/// `flexible_min`.
fn Grid(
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
            .border(.thin(.palette(.text_color)))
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
        .padding(.xy(row_padding, 8))
        .spacing(cell_gap)
        .layout(.left_center)
        .background(if (header) .palette(.text_color) else .transparent)
        .border(.bottom(1, .palette(.border_color_light)))
        .children({
        for (values, widths) |value, w| {
            const cell = Text(value)
                .width(if (w == 0) .grow else .px(w))
                .fontFamily(if (header) "Barlow" else mono)
                .font(if (header) 15 else 13, 300, if (header) .palette(.background) else .palette(.text_color));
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
