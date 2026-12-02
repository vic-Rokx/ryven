//! Routes and middleware for the ryven backend.
//!
//! Every query blocks on Postgres, so its handler defers the reply and
//! hands the SQL to a worker; the event loop keeps answering everyone
//! else. There is one worker per pooled connection.
const std = @import("std");
const Allocator = std.mem.Allocator;
const reverb = @import("reverb");
const Context = reverb.Context;
const KeyStone = @import("reverb_auth").KeyStone;
const pg = @import("pg_orm").pg;
const errors = @import("reverb_errors");
const Settings = @import("Settings.zig");
const catalog = @import("catalog.zig");
const query = @import("query.zig");
const History = @import("history.zig").History;
/// The built frontend, when this binary carries it (`-Dsite`).
const site = @import("site");

/// Whether this backend serves the dashboard itself, rather than the API
/// alone beside a frontend served elsewhere.
pub const serves_site = site.files.len > 0;

/// The dashboard's pages. Each answers with the app's shell,
/// `template.html`, and the app shows the page for the path. A page added
/// to the frontend needs its route here too.
pub const pages = [_][]const u8{ "/", "/queries", "/sessions", "/advisors", "/roles", "/wal", "/database", "/extensions", "/sql_editor", "/router", "/errors", "/auth/login", "/auth/callback" };

pub const Config = struct {
    host: []const u8 = "127.0.0.1",
    port: u16 = 8080,
    max: usize = 256,
    /// The largest request, and also the largest response: the dashboard's
    /// wasm (a few MB) is one. SQL is a few KB. The reverb pinned here
    /// keeps two receive buffers of this size on the event loop's stack,
    /// so the loop runs on a thread of `loop_stack_size`. Reverb 5211e50
    /// moved them off the stack; with it pinned, that thread can go.
    max_body_size: usize = 8 * 1024 * 1024,
};

/// The event loop's stack: room for two `max_body_size` buffers and the
/// handlers below them.
pub const loop_stack_size = 64 * 1024 * 1024;

pub const Server = reverb.Server(Config);

const json_type = "application/json";

const Job = struct {
    reply: *reverb.Reply,
    work: union(enum) {
        /// Owned by the job; `runJob` frees it.
        sql: struct { text: []u8, explain: bool },
        errors: ErrorsCall,
    },
};

/// One of the `/errors` routes: reverb-errors' tables, written by the app
/// being watched.
const ErrorsCall = struct {
    what: enum { groups, frames, events, args, request, paths, timeseries, set_status, delete_group, delete_resolved },
    /// A group's id, from the path.
    id: [36]u8 = @splat(0),
    status: errors.read.Status = .unresolved,

    fn writes(call: ErrorsCall) bool {
        return switch (call.what) {
            .set_status, .delete_group, .delete_resolved => true,
            else => false,
        };
    }
};

/// What the handlers need. Reverb handlers take only a `Context`, so this
/// is set once by `register`.
const State = struct {
    settings: Settings,
    io: std.Io,
    /// Threadsafe: jobs are allocated on the loop thread and freed on a
    /// worker.
    gpa: Allocator,
    db: *pg.Pool,
    queries: reverb.Workers(Job, runJob),
    history: History,
    /// `DATABASE_URL` without its password or parameters, for the
    /// overview to show.
    connection: []const u8,
};
var state: State = undefined;

/// Starts the workers and adds the routes. Call `deinit` once `listen` has
/// returned and before `server.deinit`. `settings` must have passed
/// `Settings.check`.
pub fn register(server: *Server, settings: Settings, io: std.Io, gpa: Allocator, db: *pg.Pool) !void {
    state = .{
        .settings = settings,
        .io = io,
        .gpa = gpa,
        .db = db,
        .queries = undefined,
        .history = .{ .io = io, .db = db, .statement_timeout_ms = settings.statement_timeout_ms },
        .connection = try connectionLabel(gpa, settings.database_url.?),
    };
    errdefer gpa.free(state.connection);
    try state.queries.init(gpa, io, .{ .threads = settings.pool_size, .queue = settings.query_queue });
    errdefer state.queries.deinit();
    try state.history.start();
    errdefer state.history.deinit();

    try server.useCors(.{ .cors_headers = .{
        .origin = .{ .override = settings.allowed_origin },
        .credentials = .{ .override = "true" },
    } });

    if (serves_site) {
        for (site.files) |file| try server.get(file.path, serveFile, &.{});
        for (pages) |page| try server.get(page, servePage, &.{});
    } else {
        try server.get("/", ping, &.{});
    }
    try server.get("/sql_schemas", getSchemas, &.{});
    try server.get("/dashboard/overview", getOverview, &.{});
    try server.get("/stats/database", getStatsDatabase, &.{});
    try server.get("/stats/activity", getStatsActivity, &.{});
    try server.get("/stats/tables", getStatsTables, &.{});
    try server.get("/stats/queries", getStatsQueries, &.{});
    try server.get("/stats/history", getStatsHistory, &.{});
    try server.get("/stats/connection", getStatsConnection, &.{});
    try server.get("/stats/advisors", getAdvisors, &.{});
    try server.get("/stats/statements", getStatsStatements, &.{});
    try server.get("/stats/sessions", getStatsSessions, &.{});
    try server.get("/stats/progress", getStatsProgress, &.{});
    try server.get("/stats/roles", getStatsRoles, &.{});
    try server.get("/stats/wal", getStatsWal, &.{});
    try server.get("/stats/replicas", getStatsReplicas, &.{});
    try server.get("/stats/slots", getStatsSlots, &.{});
    try server.get("/stats/extensions", getStatsExtensions, &.{});
    try server.post("/stats/sessions/:pid/cancel", postCancelSession, &.{});
    try server.post("/stats/sessions/:pid/terminate", postTerminateSession, &.{});
    try server.post("/sql_raw", postSql, &.{});
    try server.post("/sql_explain", postExplain, &.{});
    try server.get("/errors/groups", getErrorGroups, &.{});
    try server.get("/errors/groups/:id/frames", getErrorFrames, &.{});
    try server.get("/errors/groups/:id/request", getErrorRequest, &.{});
    try server.get("/errors/groups/:id/events", getErrorEvents, &.{});
    try server.get("/errors/groups/:id/paths", getErrorPaths, &.{});
    try server.get("/errors/groups/:id/args", getErrorArgs, &.{});
    try server.get("/errors/timeseries", getErrorTimeseries, &.{});
    try server.post("/errors/groups/:id/status", postErrorStatus, &.{});
    try server.delete("/errors/groups/resolved", deleteResolvedErrors, &.{});
    try server.delete("/errors/groups/:id", deleteErrorGroup, &.{});

    if (settings.signInConfigured()) try registerSignIn(server);
}

/// reverb-auth's routes for vapor's KeyStone: `/exchange/google/token`,
/// `/auth/session/{bootstrap,refresh,signout}` and
/// `/auth/validate/google/session`. Sign-in and refresh wait on Google,
/// so reverb-auth runs them on its own workers, `onSignIn` too.
fn registerSignIn(server: *Server) !void {
    const settings = &state.settings;
    try KeyStone.install(server, .{
        .clients = .{ .google = .{
            .client_id = settings.google_client_id.?,
            .client_secret = settings.google_client_secret.?,
            .redirect_uri = settings.oauth_redirect_uri,
            .token_url = settings.google_token_url,
        } },
        .session_secret = settings.session_secret.?,
        .secure_cookies = settings.secure_cookies,
        .same_site = settings.cookie_same_site,
        .on_sign_in = onSignIn,
    }, state.gpa, state.io);
}

/// Refuses anyone not on `ALLOWED_EMAILS`. On a sign-in worker; reads only
/// the settings, which never change.
pub fn onSignIn(allocator: Allocator, user: KeyStone.SignedIn) anyerror![]const u8 {
    if (!user.email_verified or !state.settings.emailAllowed(user.email)) return error.NotAllowed;
    return allocator.dupe(u8, user.subject);
}

/// Stops the workers. Queries already queued still run and send their
/// replies, so this waits for them.
pub fn deinit() void {
    state.history.deinit();
    state.queries.deinit();
    state.gpa.free(state.connection);
    if (state.settings.signInConfigured()) KeyStone.deinit();
}

fn ping(ctx: *Context) !void {
    try ctx.STRING("SUCCESS");
}

/// One of the frontend's files, as it was built in.
fn serveFile(ctx: *Context) !void {
    for (site.files) |file| {
        if (std.mem.eql(u8, file.path, ctx.route)) return send(ctx, file);
    }
    try ctx.ERROR(404, "");
}

/// A page: the app's shell, which shows the page for the path.
fn servePage(ctx: *Context) !void {
    for (site.files) |file| {
        if (std.mem.eql(u8, file.path, "/template.html")) return send(ctx, file);
    }
    try ctx.ERROR(404, "");
}

fn send(ctx: *Context, file: site.File) !void {
    try ctx.SEND(200, file.content_type, file.body);
}

fn getSchemas(ctx: *Context) !void {
    try deferQuery(ctx, catalog.schemas, false);
}

fn getOverview(ctx: *Context) !void {
    try deferQuery(ctx, catalog.overview, false);
}

fn getStatsDatabase(ctx: *Context) !void {
    try deferQuery(ctx, catalog.stats_database, false);
}

/// `?order=total|mean|calls|rows`; `total` when left out.
fn getStatsStatements(ctx: *Context) !void {
    // Reverb files a query string's pairs with the path's parameters.
    const value = if (ctx.param("order")) |p| p.value else "total";
    const order = std.meta.stringToEnum(catalog.Order, value) orelse {
        return ctx.ERROR(400, "order must be total, mean, calls or rows");
    };
    try deferQuery(ctx, catalog.statementsBy(order), false);
}

fn getStatsRoles(ctx: *Context) !void {
    try deferQuery(ctx, catalog.roles, false);
}

fn getStatsWal(ctx: *Context) !void {
    try deferQuery(ctx, catalog.wal, false);
}

fn getStatsReplicas(ctx: *Context) !void {
    try deferQuery(ctx, catalog.replicas, false);
}

fn getStatsSlots(ctx: *Context) !void {
    try deferQuery(ctx, catalog.slots, false);
}

fn getStatsExtensions(ctx: *Context) !void {
    try deferQuery(ctx, catalog.extensions, false);
}

fn getStatsSessions(ctx: *Context) !void {
    try deferQuery(ctx, catalog.sessions, false);
}

fn getStatsProgress(ctx: *Context) !void {
    try deferQuery(ctx, catalog.progress, false);
}

/// Stops the session's running statement; the session stays.
fn postCancelSession(ctx: *Context) !void {
    try signalSession(ctx, comptime catalog.signalSession("pg_cancel_backend"));
}

/// Closes the session, rolling back its transaction.
fn postTerminateSession(ctx: *Context) !void {
    try signalSession(ctx, comptime catalog.signalSession("pg_terminate_backend"));
}

/// A signal is no write to Postgres, so a read-only transaction would let
/// it through: read-only mode refuses it here.
fn signalSession(ctx: *Context, comptime sql: []const u8) !void {
    if (!try admit(ctx)) return;
    if (state.settings.read_only) {
        return ctx.ERROR(403, "the dashboard is read-only (READ_ONLY=1)");
    }
    const value = if (ctx.param("pid")) |p| p.value else "";
    const pid = std.fmt.parseInt(u31, value, 10) catch {
        return ctx.ERROR(400, "not a session's pid");
    };
    try submitQuery(ctx, try std.fmt.allocPrint(ctx.requestAllocator(), sql, .{pid}), false);
}

fn getAdvisors(ctx: *Context) !void {
    try deferQuery(ctx, catalog.advisors, false);
}

fn getStatsActivity(ctx: *Context) !void {
    try deferQuery(ctx, catalog.stats_activity, false);
}

fn getStatsTables(ctx: *Context) !void {
    try deferQuery(ctx, catalog.stats_tables, false);
}

fn getStatsQueries(ctx: *Context) !void {
    try deferQuery(ctx, catalog.stats_queries, false);
}

/// Kept in memory, so answered on the loop: no query waits behind it.
fn getStatsHistory(ctx: *Context) !void {
    if (!try admit(ctx)) return;
    const body = try state.history.json(ctx.requestAllocator());
    try ctx.SEND(200, json_type, body);
}

/// `{"url": "postgres://user@host:5432/db", "read_only": false}`: the
/// database shown, without the password, and whether the dashboard may
/// change anything.
fn getStatsConnection(ctx: *Context) !void {
    if (!try admit(ctx)) return;
    var out: std.Io.Writer.Allocating = .init(ctx.requestAllocator());
    try std.json.Stringify.value(.{ .url = state.connection, .read_only = state.settings.read_only, .name = state.settings.connection_name }, .{}, &out.writer);
    try ctx.SEND(200, json_type, out.written());
}

/// `url` without its password, query and fragment.
pub fn connectionLabel(allocator: Allocator, url: []const u8) ![]u8 {
    var uri = std.Uri.parse(url) catch return allocator.dupe(u8, "");
    uri.password = null;
    uri.query = null;
    uri.fragment = null;
    return std.fmt.allocPrint(allocator, "{f}", .{uri.fmt(.all)});
}

/// The body is the SQL, run as it is.
fn postSql(ctx: *Context) !void {
    try deferQuery(ctx, try sqlBody(ctx) orelse return, false);
}

/// The body is the SQL to explain, without `EXPLAIN`.
fn postExplain(ctx: *Context) !void {
    try deferQuery(ctx, try sqlBody(ctx) orelse return, true);
}

/// The request's SQL, or null once it has answered 400 for an empty body.
fn sqlBody(ctx: *Context) !?[]const u8 {
    const sql = std.mem.trim(u8, ctx.body(), " \t\r\n");
    if (sql.len > 0) return sql;
    try ctx.ERROR(400, "send the SQL as the request body");
    return null;
}

/// Whether the request may reach the database. Answers it when not.
///
/// With sign-in, that takes a session for an address still on the
/// allow-list. Without it the port is loopback only, but any web page the
/// user opens can still send it requests: a cross-origin POST with a text
/// body needs no preflight. So the request must come from the frontend's
/// origin; browsers set `Origin` and pages cannot forge it. With sign-in,
/// the `SameSite` session cookie stops those requests instead, and an
/// `Origin`, when sent, must still match.
fn admit(ctx: *Context) !bool {
    const settings = &state.settings;
    const origin = ctx.http_header.origin;
    if (!settings.signInConfigured()) {
        if (fromDashboard(ctx)) return true;
        try ctx.ERROR(403, "requests must come from the dashboard's origin");
        return false;
    }
    if (origin.len > 0 and !fromDashboard(ctx)) {
        try ctx.ERROR(403, "requests must come from the dashboard's origin");
        return false;
    }
    const session = KeyStone.requireAuth(ctx) catch |err| switch (err) {
        // Answered 401.
        error.AuthHeaderInvalid, error.Unauthorized => return false,
        else => return err,
    };
    // The list may have shrunk since the session was issued.
    if (settings.emailAllowed(session.email)) return true;
    try ctx.ERROR(403, "this account may not use the dashboard");
    return false;
}

/// Whether the request comes from the dashboard's page: `ALLOWED_ORIGIN`,
/// or, where this backend serves the dashboard itself, its own origin.
///
/// A page this backend served makes same-origin requests, and a browser
/// sends no `Origin` with a same-origin GET. So a GET without one is let
/// in, which is safe because the GET routes only read: a page elsewhere
/// can send one too, but cannot read the answer. Writes are POST and
/// DELETE, which always carry `Origin`.
///
/// Only from a loopback address: DNS rebinding can give a hostile page
/// this backend's address and port under the page's own name, which is
/// then its `Host`, and so refused.
fn fromDashboard(ctx: *Context) bool {
    const origin = ctx.http_header.origin;
    if (std.mem.eql(u8, origin, state.settings.allowed_origin)) return true;
    if (!serves_site) return false;
    const host = ctx.http_header.host;
    if (!Settings.isLoopback(hostName(host))) return false;
    if (origin.len == 0) return std.mem.eql(u8, ctx.http_header.method, "GET");
    return std.mem.startsWith(u8, origin, "http://") and std.mem.eql(u8, origin["http://".len..], host);
}

/// A `Host` header's name: without its port, and an IPv6 address without
/// its brackets.
fn hostName(host: []const u8) []const u8 {
    if (std.mem.startsWith(u8, host, "[")) {
        const end = std.mem.indexOfScalar(u8, host, ']') orelse return host;
        return host[1..end];
    }
    const colon = std.mem.lastIndexOfScalar(u8, host, ':') orelse return host;
    return host[0..colon];
}

/// Answers what it can at once, and hands `sql` to a query worker.
fn deferQuery(ctx: *Context, sql: []const u8, explain: bool) !void {
    if (!try admit(ctx)) return;
    try submitQuery(ctx, sql, explain);
}

/// `deferQuery` for a request already admitted.
fn submitQuery(ctx: *Context, sql: []const u8, explain: bool) !void {
    const owned = try state.gpa.dupe(u8, sql);
    errdefer state.gpa.free(owned);
    const reply = try ctx.deferReply();
    state.queries.submit(.{ .reply = reply, .work = .{ .sql = .{ .text = owned, .explain = explain } } }) catch {
        state.gpa.free(owned);
        reply.send(503, "text/plain; charset=utf-8", "too many queries are waiting; try again shortly");
    };
}

fn getErrorGroups(ctx: *Context) !void {
    try deferErrors(ctx, .{ .what = .groups });
}

fn getErrorRequest(ctx: *Context) !void {
    try deferErrors(ctx, .{ .what = .request });
}

fn getErrorFrames(ctx: *Context) !void {
    try deferErrors(ctx, .{ .what = .frames });
}

fn getErrorEvents(ctx: *Context) !void {
    try deferErrors(ctx, .{ .what = .events });
}

fn getErrorPaths(ctx: *Context) !void {
    try deferErrors(ctx, .{ .what = .paths });
}

fn getErrorArgs(ctx: *Context) !void {
    try deferErrors(ctx, .{ .what = .args });
}

fn getErrorTimeseries(ctx: *Context) !void {
    try deferErrors(ctx, .{ .what = .timeseries });
}

/// `?status=unresolved|resolved|ignored`.
fn postErrorStatus(ctx: *Context) !void {
    // Reverb files a query string's pairs with the path's parameters.
    const value = if (ctx.param("status")) |p| p.value else "";
    const status = std.meta.stringToEnum(errors.read.Status, value) orelse {
        return ctx.ERROR(400, "status must be unresolved, resolved or ignored");
    };
    try deferErrors(ctx, .{ .what = .set_status, .status = status });
}

fn deleteErrorGroup(ctx: *Context) !void {
    try deferErrors(ctx, .{ .what = .delete_group });
}

fn deleteResolvedErrors(ctx: *Context) !void {
    try deferErrors(ctx, .{ .what = .delete_resolved });
}

/// As `deferQuery`, for an `/errors` route; takes the group's id from the
/// path when the route has one.
fn deferErrors(ctx: *Context, call: ErrorsCall) !void {
    if (!try admit(ctx)) return;
    if (call.writes() and state.settings.read_only) {
        return ctx.ERROR(403, "the dashboard is read-only (READ_ONLY=1)");
    }
    var c = call;
    if (ctx.param("id")) |id| {
        if (id.value.len != c.id.len) return ctx.ERROR(400, "not an error group's id");
        @memcpy(&c.id, id.value);
    }
    const reply = try ctx.deferReply();
    state.queries.submit(.{ .reply = reply, .work = .{ .errors = c } }) catch {
        reply.send(503, "text/plain; charset=utf-8", "too many queries are waiting; try again shortly");
    };
}

fn runJob(job: Job) void {
    var arena: std.heap.ArenaAllocator = .init(state.gpa);
    defer arena.deinit();
    switch (job.work) {
        .sql => |sql| {
            defer state.gpa.free(sql.text);
            const answer = query.run(state.db, arena.allocator(), sql.text, .{
                .statement_timeout_ms = state.settings.statement_timeout_ms,
                .read_only = state.settings.read_only,
                .explain = sql.explain,
            }) catch |err| {
                std.log.err("query: {any}", .{err});
                return job.reply.send(500, "text/plain; charset=utf-8", "the database could not be reached");
            };
            job.reply.send(answer.status, json_type, answer.body);
        },
        .errors => |call| {
            const body = runErrors(arena.allocator(), call) catch |err| return switch (err) {
                error.InvalidId => job.reply.send(400, "text/plain; charset=utf-8", "not an error group's id"),
                error.NotFound => job.reply.send(404, "text/plain; charset=utf-8", "no such error group"),
                else => {
                    std.log.err("errors: {any}", .{err});
                    job.reply.send(500, "text/plain; charset=utf-8", "the error tables could not be read");
                },
            };
            job.reply.send(200, json_type, body);
        },
    }
}

/// The request behind a group's latest report that had one, as a JSON
/// object (`method`, `url`, `body`, `status_code`, `elapsed_ms`), or
/// `null`: reverb-errors keeps those of a request, not its headers. The
/// errors page shows it, replays it, and opens it in the API tester.
fn latestRequest(conn: *pg.Conn, arena: Allocator, id: []const u8) ![]const u8 {
    if (!isUuid(id)) return error.InvalidId;
    var row = (conn.row(
        \\SELECT coalesce((
        \\  SELECT json_build_object('method', request_method, 'url', request_url, 'body', request_body,
        \\    'status_code', request_status_code, 'elapsed_ms', request_elapsed_ms)::text
        \\  FROM error_reports
        \\  WHERE group_id = $1::uuid AND request_url IS NOT NULL
        \\  ORDER BY timestamp DESC LIMIT 1
        \\), 'null')
    , .{id}) catch |err| {
        // Before the app has recorded anything, there are no tables.
        if (conn.err) |pg_err| if (std.mem.eql(u8, pg_err.code, "42P01")) return "null";
        return err;
    }) orelse return "null";
    defer row.deinit() catch {};
    return arena.dupe(u8, try row.get([]const u8, 0));
}

/// The ways a group's recent reports reached the crash: each distinct run
/// of app frames (none under `lib/`), innermost first, with how many
/// reports took it and when one last did, the most taken first. A group is
/// one crash site, so its reports can still come from different callers.
fn crashPaths(conn: *pg.Conn, arena: Allocator, id: []const u8) ![]const u8 {
    if (!isUuid(id)) return error.InvalidId;
    var row = (conn.row(
        \\WITH recent AS (
        \\  SELECT id, timestamp FROM error_reports WHERE group_id = $1::uuid
        \\  ORDER BY timestamp DESC LIMIT 1000
        \\), stacks AS (
        \\  SELECT r.timestamp,
        \\    coalesce(jsonb_agg(jsonb_build_object('function', f.function_name, 'file', f.file, 'line', f.line)
        \\      ORDER BY f.position) FILTER (WHERE f.id IS NOT NULL AND coalesce(f.file, '') NOT LIKE 'lib/%'), '[]') AS frames
        \\  FROM recent r LEFT JOIN stack_frames f ON f.error_report_id = r.id
        \\  GROUP BY r.id, r.timestamp
        \\)
        \\SELECT coalesce(json_agg(p ORDER BY p.count DESC, p.last_seen DESC), '[]')::text FROM (
        \\  SELECT frames, count(*) AS count,
        \\    floor(extract(epoch FROM max(timestamp)) * 1000)::bigint::text AS last_seen
        \\  FROM stacks GROUP BY frames
        \\  ORDER BY count(*) DESC, max(timestamp) DESC LIMIT 6
        \\) p
    , .{id}) catch |err| {
        if (conn.err) |pg_err| if (std.mem.eql(u8, pg_err.code, "42P01")) return "[]";
        return err;
    }) orelse return "[]";
    defer row.deinit() catch {};
    return arena.dupe(u8, try row.get([]const u8, 0));
}

fn isUuid(id: []const u8) bool {
    if (id.len != 36) return false;
    for (id, 0..) |c, i| switch (i) {
        8, 13, 18, 23 => if (c != '-') return false,
        else => if (!std.ascii.isHex(c)) return false,
    };
    return true;
}

/// On a connection reset as for a query, so nothing an earlier query set
/// (a `search_path`, say) changes what is read.
fn runErrors(arena: Allocator, call: ErrorsCall) ![]const u8 {
    const conn = try state.db.acquire();
    defer state.db.release(conn);
    try query.reset(conn, .{
        .statement_timeout_ms = state.settings.statement_timeout_ms,
        .read_only = state.settings.read_only,
    });
    const id: []const u8 = &call.id;
    return switch (call.what) {
        .groups => errors.read.groups(conn, arena),
        .frames => errors.read.frames(conn, arena, id),
        .events => errors.read.events(conn, arena, id),
        .args => errors.read.args(conn, arena, id),
        .request => latestRequest(conn, arena, id),
        .paths => crashPaths(conn, arena, id),
        .timeseries => errors.read.timeseries(conn, arena),
        .set_status => {
            try errors.read.setStatus(conn, id, call.status);
            return "{}";
        },
        .delete_group => {
            try errors.read.deleteGroup(conn, id);
            return "{}";
        },
        .delete_resolved => std.fmt.allocPrint(arena, "{{\"deleted\":{d}}}", .{try errors.read.deleteResolved(conn)}),
    };
}
