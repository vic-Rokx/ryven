//! `/sessions`: who is connected to the database and what each is doing,
//! from `GET /stats/sessions`, every 5 s while the page is open. A session
//! that holds a lock others wait for shows first, with the ones it
//! blocks under it. Each session can be cancelled (its statement stops)
//! or terminated (it is closed, and its transaction rolled back), unless
//! the backend is read-only. Above them, the maintenance running now
//! (`GET /stats/progress`): VACUUM, ANALYZE, index builds and the rest,
//! each with its phase and how far it has got.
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
const mono = "IBM Plex Mono,monospace";
const refresh_ms = 5000;

var sessions: Overview.Section = .{ .path = "/stats/sessions" };
var progress: Overview.Section = .{ .path = "/stats/progress" };

/// Which sessions the list shows: `busy` is all but the plain idle ones.
const Filter = enum {
    busy,
    waiting,
    idle,
    all,
};

var shown: Filter = .busy;
/// The pid whose Terminate was pressed once, to be pressed again.
var confirming: ?i64 = null;
/// While the page is open; the refresh stops when it closes.
var open = false;

pub fn init() void {
    sessions.arena = .init(Vapor.lib.allocator_global);
    progress.arena = .init(Vapor.lib.allocator_global);
    Vapor.Page(.{ .route = "/sessions" }, render, null);
}

fn mount() void {
    open = true;
    Overview.loadConnection();
    load();
}

fn unmount() void {
    open = false;
    confirming = null;
    Vapor.lib.cancelTimeout("sessions-refresh");
}

fn load() void {
    for ([_]*Overview.Section{ &sessions, &progress }) |section| {
        Vapor.fetch(backend.url(section.path), .{
            .method = .GET,
            .use_credentials = true,
        }).handle(Overview.Section.take, .{section});
    }
    Vapor.timeout("sessions-refresh", refresh_ms, tick, .{});
}

fn tick() void {
    if (open) load();
}

fn show(filter: Filter) void {
    shown = filter;
}

fn copy(sql: []const u8) void {
    Vapor.Clipboard.copy(sql);
    Toast.success(.{ .title = "Copied", .description = "The statement is on the clipboard" });
}

fn openInEditor(sql: []const u8) void {
    QueryStore.addQueryWith(sql);
    Vapor.navigate("/sql_editor");
}

const Signal = enum {
    cancel,
    terminate,

    fn done(signal: Signal) []const u8 {
        return switch (signal) {
            .cancel => "Its statement was cancelled",
            .terminate => "The session was closed",
        };
    }
};

fn cancel(pid: i64) void {
    send(pid, .cancel);
}

/// The first press asks; the second closes the session.
fn terminate(pid: i64) void {
    if (confirming != pid) {
        confirming = pid;
        return;
    }
    confirming = null;
    send(pid, .terminate);
}

fn send(pid: i64, signal: Signal) void {
    Vapor.fetch(backend.url(Vapor.fmtln("/stats/sessions/{d}/{s}", .{ pid, @tagName(signal) })), .{
        .method = .POST,
        .use_credentials = true,
    }).handle(signalled, .{signal});
}

/// One row, `signalled`, when the session was there: false when the
/// dashboard's role may not signal it (another role's, without
/// pg_signal_backend). No row when it had already gone.
fn signalled(result: Vapor.Fetch.Result, signal: Signal) void {
    switch (result) {
        .ok => |resp| if (std.mem.indexOf(u8, resp.body, "[[true]]") != null)
            Toast.success(.{ .title = "Done", .description = signal.done() })
        else if (std.mem.indexOf(u8, resp.body, "[[false]]") != null)
            Toast.err(.{ .title = "Not allowed", .description = "The dashboard's role may not signal that session; it needs pg_signal_backend" })
        else
            Toast.err(.{ .title = "Nothing to do", .description = "That session has already ended" }),
        .err => |resp| Toast.err(.{ .title = "Refused", .description = if (resp.kind == .http) resp.body else "The backend could not be reached" }),
    }
    load();
}

// ── A session's row, read ───────────────────────────────────────────────

fn state(a: Answer, row: []const std.json.Value) []const u8 {
    return text(a.get(row, "state"));
}

fn isWaiting(a: Answer, row: []const std.json.Value) bool {
    return text(a.get(row, "blocked_by")).len > 0;
}

fn isIdle(a: Answer, row: []const std.json.Value) bool {
    return std.mem.eql(u8, state(a, row), "idle");
}

fn blocking(a: Answer, row: []const std.json.Value) i64 {
    return int(a.get(row, "blocking")) orelse 0;
}

fn matches(filter: Filter, a: Answer, row: []const std.json.Value) bool {
    return switch (filter) {
        .busy => !isIdle(a, row),
        .waiting => isWaiting(a, row),
        .idle => isIdle(a, row),
        .all => true,
    };
}

/// Whether `pid` is among the comma-separated `blocked_by`.
fn blockedBy(a: Answer, row: []const std.json.Value, pid: i64) bool {
    var pids = std.mem.splitScalar(u8, text(a.get(row, "blocked_by")), ',');
    while (pids.next()) |p| {
        if ((std.fmt.parseInt(i64, p, 10) catch continue) == pid) return true;
    }
    return false;
}

fn seconds(a: Answer, row: []const std.json.Value, name: []const u8) []const u8 {
    const s = int(a.get(row, name)) orelse return "–";
    return Overview.duration(@floatFromInt(s));
}

// ── Page ────────────────────────────────────────────────────────────────

pub fn render() void {
    Stack()
        .onMount(mount, .{})
        .onDestroy(unmount, .{})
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
                Overview.Heading("Sessions");
                Text(if (Overview.read_only)
                    "Who is connected and what each is doing, every 5 seconds. The dashboard is read-only, so nothing here can be stopped."
                else
                    "Who is connected and what each is doing, every 5 seconds. Cancel stops a session's statement; Terminate closes the session and rolls its transaction back.")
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
        switch (progress.state) {
            .ready => |a| if (a.rows.len > 0) InProgress(a),
            // Before Postgres 14 some of the views are missing; the
            // sessions still show.
            .loading, .failed => {},
        }
        switch (sessions.state) {
            .loading => Text("Loading…").font(14, 300, Theme.text_secondary).end(),
            .failed => |f| Overview.Problem(f.message),
            .ready => |a| Sessions(a),
        }
        Vapor.Spacer(64).end();
    });
}

fn Sessions(a: Answer) void {
    var counts = std.EnumArray(Filter, usize).initFill(0);
    var blockers: usize = 0;
    for (a.rows) |row| {
        for (std.enums.values(Filter)) |f| {
            if (matches(f, a, row)) counts.getPtr(f).* += 1;
        }
        if (blocking(a, row) > 0) blockers += 1;
    }
    if (blockers > 0) Locks(a);
    Stack()
        .width(.percent(100))
        .spacing(24)
        .children({
        Row()
            .spacing(16)
            .wrap(.wrap)
            .children({
            for (std.enums.values(Filter)) |f| {
                Button(show, .{f})
                    .pointer()
                    .background(.transparent)
                    .padding(.all(0))
                    .children({
                    Text(Vapor.fmtln("[{s} {d}]", .{ @tagName(f), counts.get(f) }))
                        .fontFamily(mono)
                        .font(15, 300, if (f == shown) .palette(.text_color) else Theme.text_secondary)
                        .end();
                });
            }
        });
        if (counts.get(shown) == 0) {
            Text(switch (shown) {
                .busy => "Every session is idle.",
                .waiting => "No session is waiting on a lock.",
                .idle => "No session is idle.",
                .all => "No other session is connected.",
            }).font(14, 300, Theme.text_secondary).end();
        }
        for (a.rows) |row| {
            if (matches(shown, a, row)) Session(a, row);
        }
    });
}

/// Whether `pid` waits, directly or down a chain, on `root`.
fn waitsOn(a: Answer, pid: i64, root: i64, depth: usize) bool {
    if (depth > 16) return false;
    for (a.rows) |row| {
        if ((int(a.get(row, "pid")) orelse continue) != pid) continue;
        if (blockedBy(a, row, root)) return true;
        var pids = std.mem.splitScalar(u8, text(a.get(row, "blocked_by")), ',');
        while (pids.next()) |p| {
            const next = std.fmt.parseInt(i64, p, 10) catch continue;
            if (waitsOn(a, next, root, depth + 1)) return true;
        }
        return false;
    }
    return false;
}

/// Each chain's head (a session others wait on, waiting on no one), with
/// every session waiting on it, directly or behind another. A session in
/// the middle of a chain shows once, under its head.
fn Locks(a: Answer) void {
    Stack()
        .width(.percent(100))
        .spacing(16)
        .padding(.{ .top = 16 })
        .border(.sharp(.{ .top = 2 }, .palette(.danger)))
        .children({
        Row()
            .layout(.left_center)
            .spacing(8)
            .children({
            Icon(.exclamation_triangle).font(18, 400, .palette(.danger)).end();
            Text("Waiting on a lock").font(18, 300, .palette(.text_color)).end();
        });
        for (a.rows) |row| {
            if (blocking(a, row) == 0 or isWaiting(a, row)) continue;
            const pid = int(a.get(row, "pid")) orelse continue;
            var behind: usize = 0;
            for (a.rows) |other| {
                if (waitsOn(a, int(a.get(other, "pid")) orelse continue, pid, 0)) behind += 1;
            }
            Stack()
                .width(.percent(100))
                .spacing(8)
                .children({
                Text(Vapor.fmtln("pid {d} · {s} · in its transaction {s}, holding up {d}", .{
                    pid,
                    who(a, row),
                    seconds(a, row, "transaction_seconds"),
                    behind,
                })).fontFamily(mono).font(13, 400, .palette(.text_color)).end();
                for (a.rows) |other| {
                    const other_pid = int(a.get(other, "pid")) orelse continue;
                    if (!waitsOn(a, other_pid, pid, 0)) continue;
                    Text(Vapor.fmtln("└ pid {d} · {s} · waiting {s} for {s}", .{
                        int(a.get(other, "pid")) orelse 0,
                        who(a, other),
                        seconds(a, other, "seconds_in_state"),
                        text(a.get(other, "waiting_for")),
                    })).fontFamily(mono).font(13, 300, Theme.text_muted).inlineStyle("padding-left: 16px; overflow-wrap: anywhere;", .{}).end();
                }
            });
        }
    });
}

/// The maintenance running now, each over a bar of how far it has got.
fn InProgress(a: Answer) void {
    Stack()
        .width(.percent(100))
        .spacing(20)
        .padding(.{ .top = 16 })
        .border(.sharp(.{ .top = 2 }, .palette(.text_color)))
        .children({
        Row()
            .layout(.left_center)
            .spacing(8)
            .children({
            Icon(.gear).font(18, 400, .palette(.text_color)).end();
            Text("In progress").font(18, 300, .palette(.text_color)).end();
        });
        for (a.rows) |row| Running(a, row);
    });
}

fn Running(a: Answer, row: []const std.json.Value) void {
    const relation = text(a.get(row, "relation"));
    const done = int(a.get(row, "done"));
    const total = int(a.get(row, "total"));
    const unit = text(a.get(row, "unit"));
    const automatic = a.get(row, "automatic") == .bool and a.get(row, "automatic").bool;
    Stack()
        .width(.percent(100))
        .spacing(8)
        .children({
        Row()
            .width(.percent(100))
            .layout(.left_center)
            .wrap(.wrap)
            .spacing(12)
            .children({
            Text(Vapor.fmtln("{s}{s}{s}", .{ text(a.get(row, "command")), if (relation.len > 0) " " else "", relation }))
                .fontFamily(mono)
                .font(15, 400, .palette(.text_color))
                .inlineStyle("overflow-wrap: anywhere;", .{})
                .end();
            if (automatic) Text("autovacuum").font(13, 300, Theme.text_muted).end();
            Text(Vapor.fmtln("pid {d} · {s}", .{ int(a.get(row, "pid")) orelse 0, seconds(a, row, "seconds") }))
                .font(13, 300, Theme.text_muted)
                .end();
        });
        const phase = text(a.get(row, "phase"));
        if (done != null and total != null and total.? > 0)
            Overview.Meter(phase, Vapor.fmtln("{s} of {s} {s} · {d}%", .{
                amount(done.?, unit),
                amount(total.?, unit),
                if (std.mem.eql(u8, unit, "bytes")) "" else unit,
                @divFloor(@min(done.?, total.?) * 100, total.?),
            }), @as(f64, @floatFromInt(done.?)) / @as(f64, @floatFromInt(total.?)))
        else
            Text(Vapor.fmtln("{s}{s}{s}", .{ phase, if (done != null) " · " else "", if (done) |d| Vapor.fmtln("{s} {s} so far", .{ amount(d, unit), if (std.mem.eql(u8, unit, "bytes")) "" else unit }) else "" }))
                .font(13, 300, .palette(.text_color))
                .end();
    });
}

/// Bytes as "1.4 MB", blocks and rows as "2.3M".
fn amount(n: i64, unit: []const u8) []const u8 {
    return if (std.mem.eql(u8, unit, "bytes")) Overview.bytes(n) else Overview.compact(n);
}

/// "alice · psql · 10.0.0.4", leaving out what is not there.
fn who(a: Answer, row: []const std.json.Value) []const u8 {
    const user = text(a.get(row, "user_name"));
    const app = text(a.get(row, "application_name"));
    const client = text(a.get(row, "client"));
    return Vapor.fmtln("{s}{s}{s}{s}{s}", .{
        if (user.len > 0) user else "?",
        if (app.len > 0) " · " else "",
        app,
        if (client.len > 0) " · " else "",
        if (client.len > 0) client else "",
    });
}

fn Session(a: Answer, row: []const std.json.Value) void {
    const pid = int(a.get(row, "pid")) orelse 0;
    const sql = text(a.get(row, "query"));
    const wait_type = text(a.get(row, "wait_event_type"));
    const blocks = blocking(a, row);
    const waiting_for = text(a.get(row, "waiting_for"));
    // Open, under a rule: red when it holds others up or waits.
    Stack()
        .width(.percent(100))
        .padding(.{ .top = 16 })
        .spacing(14)
        .border(.sharp(.{ .top = 1 }, if (blocks > 0 or isWaiting(a, row)) .palette(.danger) else .palette(.border_color_light)))
        .children({
        Row()
            .width(.percent(100))
            .layout(.left_center)
            .wrap(.wrap)
            .spacing(12)
            .children({
            Text(Vapor.fmtln("pid {d}", .{pid})).fontFamily(mono).font(15, 400, .palette(.text_color)).end();
            StateTag(a, row);
            Text(who(a, row)).font(13, 300, Theme.text_muted).inlineStyle("overflow-wrap: anywhere;", .{}).end();
        });
        Row()
            .width(.percent(100))
            .wrap(.wrap)
            .spacing(28)
            .responsive(.mobile, .{ .spacing = 16 })
            .children({
            Figure(if (isIdle(a, row)) "Idle for" else "In this state", seconds(a, row, "seconds_in_state"));
            Figure("Transaction", seconds(a, row, "transaction_seconds"));
            Figure("Connected", seconds(a, row, "connected_seconds"));
            if (wait_type.len > 0) Figure("Waiting on", Vapor.fmtln("{s}: {s}", .{ wait_type, text(a.get(row, "wait_event")) }));
            if (waiting_for.len > 0) Figure("For", waiting_for);
            if (blocks > 0) Figure("Blocks", Vapor.fmtln("{d} session{s}", .{ blocks, if (blocks == 1) "" else "s" }));
        });
        if (sql.len > 0) Text(sql)
            .fontFamily(mono)
            .font(13, 400, if (isIdle(a, row)) Theme.text_muted else .palette(.text_color))
            .inlineStyle("display: -webkit-box; -webkit-line-clamp: 3; -webkit-box-orient: vertical; overflow: hidden; white-space: pre-wrap; overflow-wrap: anywhere;", .{})
            .end();
        Row()
            .wrap(.wrap)
            .spacing(8)
            .children({
            if (sql.len > 0) {
                Action(copy, .{sql}, .clipboard, "Copy", false);
                Action(openInEditor, .{sql}, .braces, "Open in editor", false);
            }
            if (!Overview.read_only) {
                if (std.mem.eql(u8, state(a, row), "active")) Action(cancel, .{pid}, .x_circle, "Cancel", false);
                Action(terminate, .{pid}, .exclamation_octagon, if (confirming == pid) "Terminate? Press again" else "Terminate", true);
            }
        });
    });
}

/// The state as a tag: waiting in red, a transaction left open in outline
/// red, active solid, idle in outline.
fn StateTag(a: Answer, row: []const std.json.Value) void {
    const s = state(a, row);
    const waiting = isWaiting(a, row);
    const in_transaction = std.mem.startsWith(u8, s, "idle in transaction");
    const active = std.mem.eql(u8, s, "active");
    const label = if (waiting) "waiting" else if (s.len > 0) s else "unknown";
    Text(label)
        .fontFamily(mono)
        .font(11, 400, if (waiting) .white else if (active) .palette(.background) else if (in_transaction) .palette(.danger) else .palette(.text_color))
        .padding(.xy(8, 3))
        .background(if (waiting) .palette(.danger) else if (active) .palette(.text_color) else .transparent)
        .border(.thin(if (waiting or in_transaction) .palette(.danger) else .palette(.text_color)))
        .inlineStyle("text-transform: uppercase; letter-spacing: 0.06em;", .{})
        .end();
}

fn Figure(label: []const u8, value: []const u8) void {
    Stack()
        .spacing(2)
        .children({
        Text(label).font(12, 300, Theme.text_muted).end();
        Text(value).fontFamily(mono).font(15, 300, .palette(.text_color)).end();
    });
}

fn Action(comptime action: anytype, args: anytype, icon: Vapor.IconTokens, label: []const u8, danger: bool) void {
    const color: Vapor.Types.Color = if (danger) .palette(.danger) else .palette(.text_color);
    Button(action, args)
        .ariaLabel(label)
        .layout(.center)
        .spacing(6)
        .padding(.xy(10, 6))
        .pointer()
        .background(.transparent)
        .border(.thin(if (danger) color else .palette(.border_color_light)))
        .textColor(color)
        .hover(.{ .background = color, .text_color = if (danger) .white else .palette(.background) })
        .children({
        Icon(icon).font(13, 400, null).end();
        Text(label).font(13, 300, null).inlineStyle("white-space: nowrap;", .{}).end();
    });
}
