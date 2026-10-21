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
const Settings = @import("Settings.zig");
const catalog = @import("catalog.zig");
const query = @import("query.zig");

pub const Config = struct {
    host: []const u8 = "127.0.0.1",
    port: u16 = 8080,
    max: usize = 256,
    /// Reverb puts a receive buffer of this size on the stack, so it stays
    /// well under the 8 MB main-thread stack. SQL is a few KB.
    max_body_size: usize = 1024 * 1024,
};

pub const Server = reverb.Server(Config);

const json_type = "application/json";

const Job = struct {
    reply: *reverb.Reply,
    /// Owned by the job; `runQuery` frees it.
    sql: []u8,
    explain: bool,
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
    queries: reverb.Workers(Job, runQuery),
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
    };
    try state.queries.init(gpa, io, .{ .threads = settings.pool_size, .queue = settings.query_queue });
    errdefer state.queries.deinit();

    try server.useCors(.{ .cors_headers = .{
        .origin = .{ .override = settings.allowed_origin },
        .credentials = .{ .override = "true" },
    } });

    try server.get("/", ping, &.{});
    try server.get("/sql_schemas", getSchemas, &.{});
    try server.get("/dashboard/overview", getOverview, &.{});
    try server.post("/sql_raw", postSql, &.{});
    try server.post("/sql_explain", postExplain, &.{});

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
    state.queries.deinit();
    if (state.settings.signInConfigured()) KeyStone.deinit();
}

fn ping(ctx: *Context) !void {
    try ctx.STRING("SUCCESS");
}

fn getSchemas(ctx: *Context) !void {
    try deferQuery(ctx, catalog.schemas, false);
}

fn getOverview(ctx: *Context) !void {
    try deferQuery(ctx, catalog.overview, false);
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
        if (std.mem.eql(u8, origin, settings.allowed_origin)) return true;
        try ctx.ERROR(403, "requests must come from the dashboard's origin");
        return false;
    }
    if (origin.len > 0 and !std.mem.eql(u8, origin, settings.allowed_origin)) {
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

/// Answers what it can at once, and hands `sql` to a query worker.
fn deferQuery(ctx: *Context, sql: []const u8, explain: bool) !void {
    if (!try admit(ctx)) return;
    const owned = try state.gpa.dupe(u8, sql);
    errdefer state.gpa.free(owned);
    const reply = try ctx.deferReply();
    state.queries.submit(.{ .reply = reply, .sql = owned, .explain = explain }) catch {
        state.gpa.free(owned);
        reply.send(503, "text/plain; charset=utf-8", "too many queries are waiting; try again shortly");
    };
}

fn runQuery(job: Job) void {
    defer state.gpa.free(job.sql);
    var arena: std.heap.ArenaAllocator = .init(state.gpa);
    defer arena.deinit();
    const answer = query.run(state.db, arena.allocator(), job.sql, .{
        .statement_timeout_ms = state.settings.statement_timeout_ms,
        .read_only = state.settings.read_only,
        .explain = job.explain,
    }) catch |err| {
        std.log.err("query: {any}", .{err});
        return job.reply.send(500, "text/plain; charset=utf-8", "the database could not be reached");
    };
    job.reply.send(answer.status, json_type, answer.body);
}
