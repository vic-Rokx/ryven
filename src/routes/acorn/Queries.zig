//! `/queries`: the statements that took the database's time, from
//! `GET /stats/statements` (pg_stat_statements), without the dashboard's
//! own. Sorted by total time, average, calls or rows; each with its share
//! of all the time, its spread and cache hits, and buttons to copy it,
//! open it in the editor, or open an EXPLAIN of it there.
const std = @import("std");
const Vapor = @import("vapor");
const Text = Vapor.Text;
const Box = Vapor.Box;
const Row = Vapor.Row;
const Stack = Vapor.Stack;
const Icon = Vapor.Icon;
const Button = Vapor.Button;
const Toast = @import("opaque-ui").Toast;
const backend = @import("../backend.zig");
const Overview = @import("Overview.zig");
const QueryStore = @import("QueryStore.zig");
const Theme = Overview.Theme;
const Answer = Overview.Answer;
const text = Overview.text;
const int = Overview.int;
const float = Overview.float;
const mono = "IBM Plex Mono,monospace";

/// The backend's `?order=`, with the name each sort is shown by.
const Order = enum {
    total,
    mean,
    calls,
    rows,

    fn label(order: Order) []const u8 {
        return switch (order) {
            .total => "total time",
            .mean => "average",
            .calls => "calls",
            .rows => "rows",
        };
    }

    fn path(order: Order) []const u8 {
        return switch (order) {
            inline else => |o| "/stats/statements?order=" ++ @tagName(o),
        };
    }
};

var sorted_by: Order = .total;
var statements: Overview.Section = .{ .path = Order.total.path() };

pub fn init() void {
    statements.arena = .init(Vapor.lib.allocator_global);
    Vapor.Page(.{ .route = "/queries" }, render, null);
}

/// Asks for the list in `order`: on opening the page, on a new sort, and
/// from the refresh button.
fn load() void {
    statements.path = sorted_by.path();
    Vapor.fetch(backend.url(statements.path), .{
        .method = .GET,
        .use_credentials = true,
    }).handle(Overview.Section.take, .{&statements});
}

fn sortBy(o: Order) void {
    sorted_by = o;
    load();
}

fn copy(sql: []const u8) void {
    Vapor.Clipboard.copy(sql);
    Toast.success(.{ .title = "Copied", .description = "The statement is on the clipboard" });
}

fn openInEditor(sql: []const u8) void {
    QueryStore.addQueryWith(sql);
    Vapor.navigate("/sql_editor");
}

/// Its plan, in the editor, to run there. A statement Postgres counted with
/// `$1` for its values needs `GENERIC_PLAN` (16 and later) to be planned
/// without them; `version` is the server's number, 160000 for 16.0.
pub fn explain(sql: []const u8, version: i64) []const u8 {
    const generic = std.mem.indexOfScalar(u8, sql, '$') != null and version >= 160000;
    return Vapor.fmtln("EXPLAIN {s}{s}", .{ if (generic) "(GENERIC_PLAN) " else "", sql });
}

pub fn openExplain(sql: []const u8, version: i64) void {
    openInEditor(explain(sql, version));
}

/// What a statement's time says to do, when it says something. Slow on
/// every run and reading much (8 MB or more a run) wants its plan read: an
/// index, often. Slow and reading little spends its time elsewhere: waiting
/// on a lock, or in what it calls. Quick but run very often is, as a rule,
/// the app asking in a loop: fetch together, or cache. `mean_ms` is the
/// average run, `calls` the runs counted, `bytes` what a run read, from
/// memory or disk.
pub fn diagnosis(mean_ms: f64, calls: i64, bytes: i64) ?[]const u8 {
    return switch (verdict(mean_ms, calls, bytes) orelse return null) {
        .scans => Vapor.fmtln("Slow on every run, reading {s} each time. Explain it: a Seq Scan over a large table usually wants an index.", .{Overview.bytes(bytes)}),
        .waits => "Slow on every run, yet it reads little: the time goes to waiting, on a lock another transaction holds (see Sessions) or in what it calls.",
        .repeats => Vapor.fmtln("Quick, but run {s} times. Often a loop in the app: fetch these together in one statement, or cache the answer.", .{Overview.count(calls)}),
    };
}

/// Which of `diagnosis`'s three a statement is, if any.
pub const Verdict = enum {
    scans,
    waits,
    repeats,

    /// The verdict in a few words, for the overview's cards.
    pub fn short(v: Verdict) []const u8 {
        return switch (v) {
            .scans => "Reads a lot: an index, likely",
            .waits => "Waits: a lock, or what it calls",
            .repeats => "Run often: a loop in the app?",
        };
    }
};

pub fn verdict(mean_ms: f64, calls: i64, bytes: i64) ?Verdict {
    if (mean_ms >= 100 and bytes >= 8 << 20) return .scans;
    if (mean_ms >= 100) return .waits;
    if (calls >= 1000 and mean_ms < 10) return .repeats;
    return null;
}

/// Milliseconds, as a person reads them: "0.04 ms", "12.3 ms", "4.8 s",
/// "53 min".
pub fn ms(value: ?f64) []const u8 {
    const v = value orelse return "–";
    if (v < 1) return Vapor.fmtln("{d:.2} ms", .{v});
    if (v < 1000) return Vapor.fmtln("{d:.1} ms", .{v});
    if (v < 60_000) return Vapor.fmtln("{d:.1} s", .{v / 1000});
    if (v < 3_600_000) return Vapor.fmtln("{d:.0} min", .{v / 60_000});
    return Vapor.fmtln("{d:.1} h", .{v / 3_600_000});
}

pub fn render() void {
    Stack()
        .onMount(load, .{})
        .width(.percent(100))
        .padding(.all(28))
        .responsive(.mobile, .{ .padding = .all(16) })
        .spacing(32)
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
                Overview.Heading("Queries");
                Text("What took the database's time since its statistics were last reset, from pg_stat_statements. The dashboard's own reads are left out.")
                    .font(14, 300, Theme.text_muted)
                    .end();
            });
            Button(load, .{})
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
        Row()
            .spacing(16)
            .wrap(.wrap)
            .children({
            for (std.enums.values(Order)) |o| {
                Button(sortBy, .{o})
                    .pointer()
                    .background(.transparent)
                    .padding(.all(0))
                    .children({
                    Text(Vapor.fmtln("[{s}]", .{o.label()}))
                        .fontFamily(mono)
                        .font(15, 300, if (o == sorted_by) .palette(.text_color) else Theme.text_secondary)
                        .end();
                });
            }
        });
        switch (statements.state) {
            .loading => Text("Loading…").font(14, 300, Theme.text_secondary).end(),
            .failed => |f| if (std.mem.eql(u8, f.code, "42P01"))
                NotInstalled()
            else
                Overview.Problem(f.message),
            .ready => |a| if (a.rows.len == 0)
                Text("Nothing counted yet: no statement has run since the statistics were reset.").font(14, 300, Theme.text_secondary).end()
            else
                Stack()
                    .width(.percent(100))
                    .spacing(28)
                    .children({
                    for (a.rows) |row| Statement(a, row);
                }),
        }
        Vapor.Spacer(64).end();
    });
}

fn NotInstalled() void {
    Stack()
        .spacing(12)
        .children({
        Overview.Problem("pg_stat_statements is not installed, so Postgres does not count statements.");
        Text("Add pg_stat_statements to shared_preload_libraries in postgresql.conf, restart Postgres, then run:")
            .font(14, 300, .palette(.text_color))
            .end();
        Code("CREATE EXTENSION pg_stat_statements;");
    });
}

fn Statement(a: Answer, row: []const std.json.Value) void {
    const sql = text(a.get(row, "query"));
    const share = float(a.get(row, "percent_of_time")) orelse 0;
    const calls = int(a.get(row, "calls")) orelse 0;
    const rows = int(a.get(row, "rows")) orelse 0;
    const hit = float(a.get(row, "cache_hit_ratio"));
    const temp = int(a.get(row, "temp_bytes")) orelse 0;
    const version = int(a.get(row, "server_version_num")) orelse 0;
    // Open, under a rule, as the Overview's sections are.
    Stack()
        .width(.percent(100))
        .padding(.{ .top = 16 })
        .spacing(14)
        .border(.sharp(.{ .top = 1 }, .palette(.border_color_light)))
        .children({
        // Three lines of it; the editor has the rest.
        Text(sql)
            .fontFamily(mono)
            .font(13, 400, .palette(.text_color))
            .inlineStyle("display: -webkit-box; -webkit-line-clamp: 3; -webkit-box-orient: vertical; overflow: hidden; white-space: pre-wrap; overflow-wrap: anywhere;", .{})
            .end();
        // Its share of all the statements' time.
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
            Text(Vapor.fmtln("{d:.1}% of the time", .{share}))
                .fontFamily(mono)
                .font(12, 300, Theme.text_muted)
                .end();
        });
        Row()
            .width(.percent(100))
            .wrap(.wrap)
            .spacing(28)
            .responsive(.mobile, .{ .spacing = 16 })
            .children({
            Figure("Calls", Overview.count(calls));
            Figure("Total", ms(float(a.get(row, "total_ms"))));
            Figure("Average", ms(float(a.get(row, "mean_ms"))));
            Figure("Slowest", ms(float(a.get(row, "max_ms"))));
            Figure("Spread", Vapor.fmtln("± {s}", .{ms(float(a.get(row, "stddev_ms")))}));
            Figure("Rows / call", if (calls > 0) Vapor.fmtln("{d:.1}", .{@as(f64, @floatFromInt(rows)) / @as(f64, @floatFromInt(calls))}) else "–");
            Figure("Cache hits", if (hit) |h| Vapor.fmtln("{d:.1}%", .{h * 100}) else "–");
            if (temp > 0) Figure("Spilled to disk", Overview.bytes(temp));
        });
        if (diagnosis(float(a.get(row, "mean_ms")) orelse 0, calls, int(a.get(row, "bytes_per_call")) orelse 0)) |advice| Advice(advice);
        Row()
            .wrap(.wrap)
            .spacing(8)
            .children({
            Action(copy, .{sql}, .clipboard, "Copy");
            Action(openInEditor, .{sql}, .braces, "Open in editor");
            Action(openExplain, .{ sql, version }, .diagram_3, "Explain");
        });
    });
}

/// What to do about it, beside a bulb.
pub fn Advice(advice: []const u8) void {
    Row()
        .layout(.left_center)
        .spacing(8)
        .children({
        Icon(.lightbulb).font(13, 400, .palette(.text_color)).end();
        Text(advice).font(13, 300, .palette(.text_color)).end();
    });
}

fn Figure(label: []const u8, value: []const u8) void {
    Stack()
        .spacing(2)
        .children({
        Text(label).font(12, 300, Theme.text_muted).end();
        Text(value).fontFamily(mono).font(15, 300, .palette(.text_color)).end();
    });
}

fn Action(comptime action: anytype, args: anytype, icon: Vapor.IconTokens, label: []const u8) void {
    Button(action, args)
        .ariaLabel(label)
        .layout(.center)
        .spacing(6)
        .padding(.xy(10, 6))
        .pointer()
        .background(.transparent)
        .border(.thin(.palette(.border_color_light)))
        .textColor(.palette(.text_color))
        .hover(.{ .background = .palette(.text_color), .text_color = .palette(.background) })
        .children({
        Icon(icon).font(13, 400, null).end();
        Text(label).font(13, 300, null).inlineStyle("white-space: nowrap;", .{}).end();
    });
}

/// SQL set as code, inverted like the editor's.
fn Code(sql: []const u8) void {
    Text(sql)
        .fontFamily(mono)
        .font(13, 400, .palette(.background))
        .background(.palette(.text_color))
        .padding(.xy(14, 12))
        .whiteSpace(.pre)
        .end();
}
