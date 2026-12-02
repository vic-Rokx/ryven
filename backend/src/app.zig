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
const history = @import("history.zig");
const History = history.History;
const cli = @import("cli.zig");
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
    /// The database shown when the request came: a switch meanwhile does
    /// not move it to another.
    on: *Connection,
    work: union(enum) {
        /// Owned by the job; `runJob` frees it.
        sql: struct { text: []u8, explain: bool },
        errors: ErrorsCall,
        /// `POST /connections/use`: the config file's connection to show,
        /// or null for the one given as a URL. Owned by the job.
        use: ?[]u8,
    },
};

/// A database the dashboard can show: the one it started with, and each
/// of the config file's it has been switched to since. Each keeps its pool
/// and its history until the backend stops, so a query still running on
/// one is never left without it, and switching back finds the charts
/// where they were.
const Connection = struct {
    /// The config file's name for it; null for a URL given as it is.
    name: ?[]const u8,
    /// `DATABASE_URL` without its password or parameters, for the
    /// dashboard to show.
    label: []const u8,
    read_only: bool,
    statement_timeout_ms: u32,
    db: *pg.Pool,
    history: History,

    fn is(connection: *const Connection, name: ?[]const u8) bool {
        if (connection.name == null or name == null) return connection.name == null and name == null;
        return std.mem.eql(u8, connection.name.?, name.?);
    }
};

/// Where the backend finds the connections it may switch to: the config
/// file, read again at each switch so one kept since (`ryven add`) is
/// there, and the environment as it was before any connection's settings
/// were put in it.
pub const Saved = struct {
    config_path: []const u8,
    base_env: *const std.process.Environ.Map,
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
    queries: reverb.Workers(Job, runJob),
    saved: ?Saved,
    /// The database shown now. Read on the loop; set by a worker.
    current: std.atomic.Value(*Connection),
    /// Guards `connections`, and so one switch at a time.
    switching: std.Io.Mutex = .init,
    /// The one `main` started with.
    first: *Connection,
    /// Every connection opened, `first` first.
    connections: std.ArrayList(*Connection) = .empty,
    /// What the connections switched to are made of, until the end.
    /// Used under `switching`.
    arena: std.heap.ArenaAllocator,
};
var state: State = undefined;

fn current() *Connection {
    return state.current.load(.acquire);
}

/// Starts the workers and adds the routes. Call `deinit` once `listen` has
/// returned and before `server.deinit`. `settings` must have passed
/// `Settings.check`.
/// With `saved`, the dashboard can switch to the config file's other
/// connections; `db` stays the caller's to close.
pub fn register(server: *Server, settings: Settings, io: std.Io, gpa: Allocator, db: *pg.Pool, saved: ?Saved) !void {
    state = .{
        .settings = settings,
        .io = io,
        .gpa = gpa,
        .queries = undefined,
        .saved = saved,
        .current = undefined,
        .first = undefined,
        .arena = .init(gpa),
    };
    errdefer state.arena.deinit();
    const first = try state.arena.allocator().create(Connection);
    const label = try connectionLabel(state.arena.allocator(), settings.database_url.?);
    first.* = .{
        .name = settings.connection_name,
        .label = label,
        .read_only = settings.read_only,
        .statement_timeout_ms = settings.statement_timeout_ms,
        .db = db,
        .history = try historyOf(db, label, settings.statement_timeout_ms),
    };
    try state.connections.append(state.arena.allocator(), first);
    state.first = first;
    state.current = .init(first);
    try state.queries.init(gpa, io, .{ .threads = settings.pool_size, .queue = settings.query_queue });
    errdefer state.queries.deinit();
    try first.history.start();
    errdefer first.history.deinit();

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
    try server.get("/connections", getConnections, &.{});
    try server.post("/connections/use", postUseConnection, &.{});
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
    for (state.connections.items) |c| c.history.deinit();
    state.queries.deinit();
    // The first pool is the caller's.
    for (state.connections.items) |c| if (c != state.first) c.db.deinit();
    state.arena.deinit();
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
    if (current().read_only) {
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

/// `?range=hour|day|week`; `hour` when left out. Kept in memory, so
/// answered on the loop: no query waits behind it.
fn getStatsHistory(ctx: *Context) !void {
    if (!try admit(ctx)) return;
    const value = if (ctx.param("range")) |p| p.value else "hour";
    const range = std.meta.stringToEnum(history.Range, value) orelse {
        return ctx.ERROR(400, "range must be hour, day or week");
    };
    const body = try current().history.json(ctx.requestAllocator(), range);
    try ctx.SEND(200, json_type, body);
}

/// `{"url": "postgres://user@host:5432/db", "read_only": false}`: the
/// database shown, without the password, and whether the dashboard may
/// change anything.
fn getStatsConnection(ctx: *Context) !void {
    if (!try admit(ctx)) return;
    try ctx.SEND(200, json_type, try connectionJson(ctx.requestAllocator(), current()));
}

fn connectionJson(allocator: Allocator, c: *const Connection) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    try std.json.Stringify.value(.{ .url = c.label, .read_only = c.read_only, .name = c.name }, .{}, &out.writer);
    return out.written();
}

/// `{"connections": [{"name", "url", "current"}]}`: the databases the
/// dashboard can show. The one given as a URL first (`name` null), when
/// there is one; then the config file's, in its order, each with its
/// `DATABASE_URL` without the password. The file is read now, so a
/// connection kept since the start is there.
fn getConnections(ctx: *Context) !void {
    if (!try admit(ctx)) return;
    const allocator = ctx.requestAllocator();
    const Listed = struct { name: ?[]const u8, url: []const u8, current: bool };
    var list: std.ArrayList(Listed) = .empty;
    const now = current();
    const first = state.first;
    if (first.name == null) try list.append(allocator, .{ .name = null, .url = first.label, .current = now == first });
    if (readConfig(allocator)) |config| {
        for (config.names(allocator) catch &.{}) |name| {
            const url = (config.get(name, "DATABASE_URL") catch null) orelse "";
            try list.append(allocator, .{ .name = name, .url = try connectionLabel(allocator, url), .current = now.is(name) });
        }
    } else if (first.name != null) {
        try list.append(allocator, .{ .name = first.name, .url = first.label, .current = true });
    }
    var out: std.Io.Writer.Allocating = .init(allocator);
    try std.json.Stringify.value(.{ .connections = list.items }, .{}, &out.writer);
    try ctx.SEND(200, json_type, out.written());
}

/// The config file, or null when there is none to switch with.
fn readConfig(allocator: Allocator) ?Settings.Config {
    const saved = state.saved orelse return null;
    const contents = std.Io.Dir.cwd().readFileAlloc(state.io, saved.config_path, allocator, .limited(256 * 1024)) catch return null;
    return .{ .contents = contents };
}

/// The body is a connection's name from the config file, or empty for
/// the one given as a URL. Opening a database waits on it, so a worker
/// does it; the answer is `/stats/connection`'s for the one now shown.
fn postUseConnection(ctx: *Context) !void {
    if (!try admit(ctx)) return;
    const name = std.mem.trim(u8, ctx.body(), " \t\r\n");
    if (name.len > 0 and !Settings.Config.validName(name)) return ctx.ERROR(400, "not a connection's name");
    const owned: ?[]u8 = if (name.len > 0) try state.gpa.dupe(u8, name) else null;
    errdefer if (owned) |o| state.gpa.free(o);
    const reply = try ctx.deferReply();
    state.queries.submit(.{ .reply = reply, .on = current(), .work = .{ .use = owned } }) catch {
        if (owned) |o| state.gpa.free(o);
        reply.send(503, "text/plain; charset=utf-8", "too many queries are waiting; try again shortly");
    };
}

/// The samples of the database `label` names, kept in the history
/// directory's file for it, if there is one.
fn historyOf(db: *pg.Pool, label: []const u8, statement_timeout_ms: u32) !History {
    return .{
        .io = state.io,
        .db = db,
        .statement_timeout_ms = statement_timeout_ms,
        .allocator = state.gpa,
        .path = if (state.settings.history_dir) |dir| try history.fileFor(state.arena.allocator(), dir, label) else null,
    };
}

/// Shows connection `name` from now on, opening it the first time.
fn use(name: ?[]const u8) !*Connection {
    state.switching.lockUncancelable(state.io);
    defer state.switching.unlock(state.io);
    for (state.connections.items) |c| if (c.is(name)) {
        state.current.store(c, .release);
        return c;
    };
    // The one given as a URL is always among them.
    const n = name orelse return error.UnknownConnection;
    const saved = state.saved orelse return error.UnknownConnection;
    const arena = state.arena.allocator();
    const config = readConfig(arena) orelse return error.UnknownConnection;
    const settings = try config.settingsFor(saved.base_env, arena, n);
    const url = settings.database_url orelse return error.NoDatabaseUrl;
    const uri = std.Uri.parse(url) catch return error.InvalidDatabaseUrl;
    const db = try pg.Pool.initUri(state.io, state.gpa, uri, .{ .size = state.settings.pool_size });
    errdefer db.deinit();
    const c = try arena.create(Connection);
    const label = try connectionLabel(arena, url);
    c.* = .{
        // The job's copy is freed when it is done.
        .name = try arena.dupe(u8, n),
        .label = label,
        .read_only = settings.read_only,
        .statement_timeout_ms = settings.statement_timeout_ms,
        .db = db,
        .history = try historyOf(db, label, settings.statement_timeout_ms),
    };
    try state.connections.append(arena, c);
    c.history.start() catch |err| std.log.warn("history for {s}: {any}", .{ n, err });
    state.current.store(c, .release);
    std.log.info("showing connection {s}", .{n});
    return c;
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
    state.queries.submit(.{ .reply = reply, .on = current(), .work = .{ .sql = .{ .text = owned, .explain = explain } } }) catch {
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
    if (call.writes() and current().read_only) {
        return ctx.ERROR(403, "the dashboard is read-only (READ_ONLY=1)");
    }
    var c = call;
    if (ctx.param("id")) |id| {
        if (id.value.len != c.id.len) return ctx.ERROR(400, "not an error group's id");
        @memcpy(&c.id, id.value);
    }
    const reply = try ctx.deferReply();
    state.queries.submit(.{ .reply = reply, .on = current(), .work = .{ .errors = c } }) catch {
        reply.send(503, "text/plain; charset=utf-8", "too many queries are waiting; try again shortly");
    };
}

fn runJob(job: Job) void {
    var arena: std.heap.ArenaAllocator = .init(state.gpa);
    defer arena.deinit();
    switch (job.work) {
        .sql => |sql| {
            defer state.gpa.free(sql.text);
            const answer = query.run(job.on.db, arena.allocator(), sql.text, .{
                .statement_timeout_ms = job.on.statement_timeout_ms,
                .read_only = job.on.read_only,
                .explain = sql.explain,
            }) catch |err| {
                std.log.err("query: {any}", .{err});
                return job.reply.send(500, "text/plain; charset=utf-8", "the database could not be reached");
            };
            job.reply.send(answer.status, json_type, answer.body);
        },
        .errors => |call| {
            const body = runErrors(job.on, arena.allocator(), call) catch |err| return switch (err) {
                error.InvalidId => job.reply.send(400, "text/plain; charset=utf-8", "not an error group's id"),
                error.NotFound => job.reply.send(404, "text/plain; charset=utf-8", "no such error group"),
                else => {
                    std.log.err("errors: {any}", .{err});
                    job.reply.send(500, "text/plain; charset=utf-8", "the error tables could not be read");
                },
            };
            job.reply.send(200, json_type, body);
        },
        .use => |name| {
            defer if (name) |n| state.gpa.free(n);
            const c = use(name) catch |err| {
                const message = switch (err) {
                    error.UnknownConnection => std.fmt.allocPrint(arena.allocator(), "no connection named {s} in the config file", .{name orelse "?"}),
                    error.InvalidConfig => std.fmt.allocPrint(arena.allocator(), "the config file does not read: every line is KEY=value, a # comment, or a [name]", .{}),
                    error.NoDatabaseUrl, error.InvalidDatabaseUrl => std.fmt.allocPrint(arena.allocator(), "{s} has no DATABASE_URL ryven can read", .{name.?}),
                    else => std.fmt.allocPrint(arena.allocator(), "could not connect to {s}: {any}{s}", .{ name.?, err, cli.openHint(err) }),
                } catch "could not switch";
                // The dashboard shows it; this is for the terminal.
                if (err != error.UnknownConnection) std.log.warn("switching: {s}", .{message});
                return job.reply.send(if (err == error.UnknownConnection) 404 else 502, "text/plain; charset=utf-8", message);
            };
            job.reply.send(200, json_type, connectionJson(arena.allocator(), c) catch "{}");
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
fn runErrors(on: *Connection, arena: Allocator, call: ErrorsCall) ![]const u8 {
    const conn = try on.db.acquire();
    defer on.db.release(conn);
    try query.reset(conn, .{
        .statement_timeout_ms = on.statement_timeout_ms,
        .read_only = on.read_only,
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
