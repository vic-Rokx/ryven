//! `/`: the database at a glance, from Postgres's own statistics
//! (`GET /stats/*`): its size and connections, what is running now, each
//! table's upkeep, and the slowest statements. It refreshes every few
//! seconds while open.
const std = @import("std");
const Vapor = @import("vapor");
const Text = Vapor.Text;
const Box = Vapor.Box;
const Row = Vapor.Row;
const Stack = Vapor.Stack;
const Icon = Vapor.Icon;
const Shell = @import("Shell.zig");
const backend = @import("../backend.zig");

pub const Theme = Shell.Theme;

const refresh_ms = 5000;
const mono = "IBM Plex Mono,monospace";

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

/// While the page is open; the refresh stops when it closes.
var open = false;

pub fn init() void {
    for (sections) |section| section.arena = .init(Vapor.lib.allocator_global);
    Vapor.Page(.{ .route = "/" }, render, null);
}

fn mount() void {
    open = true;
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
    Vapor.timeout("overview-refresh", refresh_ms, tick, .{});
}

fn tick() void {
    if (open) refresh();
}

// ── Formatting ──────────────────────────────────────────────────────────

fn bytes(n: ?i64) []const u8 {
    const value = n orelse return "–";
    const units = [_][]const u8{ "B", "kB", "MB", "GB", "TB" };
    var size: f64 = @floatFromInt(value);
    var unit: usize = 0;
    while (size >= 1024 and unit + 1 < units.len) : (unit += 1) size /= 1024;
    if (unit == 0) return Vapor.fmtln("{d} B", .{value});
    return Vapor.fmtln("{d:.1} {s}", .{ size, units[unit] });
}

/// "4.2s", "12m", "3h 5m", "2d 4h".
fn duration(seconds: ?f64) []const u8 {
    const s = seconds orelse return "–";
    if (s < 60) return Vapor.fmtln("{d:.1}s", .{s});
    const whole: u64 = @intFromFloat(s);
    if (whole < 3600) return Vapor.fmtln("{d}m", .{whole / 60});
    if (whole < 86400) return Vapor.fmtln("{d}h {d}m", .{ whole / 3600, whole % 3600 / 60 });
    return Vapor.fmtln("{d}d {d}h", .{ whole / 86400, whole % 86400 / 3600 });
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

// ── Page ────────────────────────────────────────────────────────────────

pub fn render() void {
    Stack()
        .onMount(mount, .{})
        .onDestroy(unmount, .{})
        .width(.percent(100))
        .padding(.all(28))
        .responsive(.mobile, .{ .padding = .all(16) })
        .spacing(40)
        .children({
        Summary();
        Panel("Activity", "Sessions on this database, the longest running first.", &activity, Sessions);
        Panel("Tables", "Rows, scans and upkeep; the largest first.", &tables, TableUpkeep);
        Panel("Slowest statements", "The most time in all, from pg_stat_statements.", &queries, Statements);
    });
}

fn Summary() void {
    switch (database.state) {
        .loading => Text("Loading…").font(16, 300, Theme.text_secondary).end(),
        .failed => |f| Problem(f.message),
        .ready => |a| {
            if (a.rows.len == 0) return Problem("Postgres has no statistics for this database.");
            const row = a.rows[0];
            Stack().spacing(8).children({
                Text(text(a.get(row, "database")))
                    .fontFamily("Bruno Ace")
                    .font(40, 400, .palette(.text_color))
                    .end();
                Text(Vapor.fmtln("PostgreSQL {s} · up {s}", .{
                    text(a.get(row, "version")),
                    duration(float(a.get(row, "uptime_seconds"))),
                }))
                    .fontFamily(mono)
                    .font(14, 300, Theme.text_secondary)
                    .end();
            });
            const hit = float(a.get(row, "cache_hit_ratio"));
            Box()
                .width(.percent(100))
                .wrap(.wrap)
                .spacing(16)
                .children({
                Stat("Size", bytes(int(a.get(row, "size_bytes"))), plural(int(a.get(row, "tables")), "table"));
                Stat(
                    "Connections",
                    Vapor.fmtln("{s} / {s}", .{ count(int(a.get(row, "connections"))), count(int(a.get(row, "max_connections"))) }),
                    Vapor.fmtln("{s} active, {s} idle in a transaction", .{ count(int(a.get(row, "active"))), count(int(a.get(row, "idle_in_transaction"))) }),
                );
                Stat("Cache hits", if (hit) |h| Vapor.fmtln("{d:.1}%", .{h * 100}) else "–", "of reads served from memory");
                Stat("Commits", count(int(a.get(row, "commits"))), Vapor.fmtln("{s} rolled back", .{count(int(a.get(row, "rollbacks")))}));
                Stat("Waiting locks", count(int(a.get(row, "waiting_locks"))), Vapor.fmtln("{s} deadlocks", .{count(int(a.get(row, "deadlocks")))}));
            });
        },
    }
}

fn Stat(label: []const u8, value: []const u8, detail: []const u8) void {
    Stack()
        // Three or so to a row, as wide as the row allows.
        .inlineStyle("flex: 1 1 200px;", .{})
        .padding(.all(16))
        .spacing(6)
        .border(.round(.palette(.border_color_light), .all(8)))
        .children({
        Text(label).font(13, 400, Theme.text_secondary).end();
        Text(value).fontFamily(mono).font(26, 500, .palette(.text_color)).end();
        Text(detail).font(13, 300, Theme.text_secondary).end();
    });
}

fn Panel(title: []const u8, description: []const u8, section: *Section, comptime body: fn (Answer) void) void {
    Stack()
        .width(.percent(100))
        .spacing(12)
        .children({
        Stack().spacing(4).children({
            Text(title).fontFamily("Bruno Ace").font(22, 400, .palette(.text_color)).end();
            Text(description).font(14, 300, Theme.text_secondary).end();
        });
        switch (section.state) {
            .loading => Text("Loading…").font(14, 300, Theme.text_secondary).end(),
            .failed => |f| if (section == &queries and std.mem.eql(u8, f.code, "42P01"))
                Problem("pg_stat_statements is not installed. Add it to shared_preload_libraries, restart Postgres, and run CREATE EXTENSION pg_stat_statements.")
            else
                Problem(f.message),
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

/// A table that scrolls sideways on a narrow screen. A width of 0 takes
/// the space left, and at least `flexible_min`.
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
        .border(.bottom(1, .palette(.border_color_light)))
        .children({
        for (values, widths) |value, w| {
            const cell = Text(value)
                .width(if (w == 0) .grow else .px(w))
                .fontFamily(if (header) "Barlow" else mono)
                .font(13, if (header) 500 else 300, if (header) Theme.text_secondary else .palette(.text_color));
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

fn Statements(answer: Answer) void {
    Grid(
        &.{ "Calls", "Total", "Mean", "Rows", "Query" },
        &.{ 80, 100, 90, 80, 0 },
        answer,
        struct {
            fn cell(a: Answer, row: []const std.json.Value, i: usize) []const u8 {
                return switch (i) {
                    0 => count(int(a.get(row, "calls"))),
                    1 => Vapor.fmtln("{d:.0} ms", .{float(a.get(row, "total_ms")) orelse 0}),
                    2 => Vapor.fmtln("{d:.2} ms", .{float(a.get(row, "mean_ms")) orelse 0}),
                    3 => count(int(a.get(row, "rows"))),
                    else => text(a.get(row, "query")),
                };
            }
        }.cell,
    );
}
