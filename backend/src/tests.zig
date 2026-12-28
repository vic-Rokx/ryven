//! The real routes on a real server, on an ephemeral port, driven over a
//! socket, against a real Postgres. Handler logic that needs neither is
//! tested next to it.
const std = @import("std");
const testing = std.testing;
const app = @import("app.zig");
const Settings = @import("Settings.zig");
const query = @import("query.zig");
const catalog = @import("catalog.zig");
const cli = @import("cli.zig");
const History = @import("history.zig").History;
const pg = @import("pg_orm").pg;
const errors = @import("reverb_errors");
const JWT = @import("reverb_auth").JWT;
const KeyStone = @import("reverb_auth").KeyStone;

const origin = "http://frontend.test";

/// assembler-backend's development container; see CLAUDE.md.
const default_test_database_url = "postgres://postgres:postgres@127.0.0.1:54329/assembler_test";

/// A pool on `TEST_DATABASE_URL`, with one table of ryven's own in it.
const TestDb = struct {
    pool: *pg.Pool,

    fn open() !TestDb {
        var env = try testing.environ.createMap(testing.allocator);
        defer env.deinit();
        const uri = try std.Uri.parse(env.get("TEST_DATABASE_URL") orelse default_test_database_url);
        // Probed first: pg logs a refused connection as an error, which
        // fails the test it was meant to skip.
        var host_buf: [std.Io.net.HostName.max_len]u8 = undefined;
        const host = try std.Io.net.HostName.fromUri(uri, &host_buf);
        const address = try std.Io.net.IpAddress.parse(host.bytes, uri.port orelse 5432);
        const probe = address.connect(testing.io, .{ .mode = .stream }) catch |err| {
            std.debug.print("skipped: no test database at {s}:{d} ({any}); see CLAUDE.md\n", .{ host.bytes, uri.port orelse 5432, err });
            return error.SkipZigTest;
        };
        probe.close(testing.io);
        // Two, so a test can hold one connection and query on the other.
        const pool = try pg.Pool.initUri(testing.io, testing.allocator, uri, .{ .size = 2 });
        errdefer pool.deinit();
        _ = try pool.exec("DROP TABLE IF EXISTS ryven_probe", .{});
        _ = try pool.exec(
            \\CREATE TABLE ryven_probe (
            \\  id bigserial PRIMARY KEY,
            \\  label text NOT NULL UNIQUE,
            \\  note text
            \\)
        , .{});
        _ = try pool.exec("INSERT INTO ryven_probe (label) VALUES ('a'), ('b'), ('c')", .{});
        return .{ .pool = pool };
    }

    fn close(db: TestDb) void {
        _ = db.pool.exec("DROP TABLE IF EXISTS ryven_probe", .{}) catch {};
        _ = db.pool.exec("DROP TABLE IF EXISTS trace_events, stack_frames, error_reports, error_groups", .{}) catch {};
        db.pool.deinit();
    }

    /// Runs `sql` as the routes do. Caller frees with `Ran.deinit`.
    fn run(db: TestDb, sql: []const u8, options: query.Options) !Ran {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        errdefer arena.deinit();
        const answer = try query.run(db.pool, arena.allocator(), sql, options);
        return .{ .arena = arena, .status = answer.status, .body = answer.body };
    }
};

const Ran = struct {
    arena: std.heap.ArenaAllocator,
    status: u16,
    body: []const u8,

    fn deinit(r: *Ran) void {
        r.arena.deinit();
    }

    fn json(r: *Ran) !std.json.Value {
        return std.json.parseFromSliceLeaky(std.json.Value, r.arena.allocator(), r.body, .{});
    }
};

const quick: query.Options = .{ .statement_timeout_ms = 5_000 };

const Harness = struct {
    arena: std.heap.ArenaAllocator,
    server: app.Server,
    thread: std.Thread,
    port: u16,

    /// Binds before the loop starts, so the port is connectable as soon as
    /// this returns. `h` must not move while the server runs.
    fn start(h: *Harness, db: TestDb, settings: Settings) !void {
        return h.startSaved(db, settings, null);
    }

    /// `start`, able to switch to the connections `saved` names.
    fn startSaved(h: *Harness, db: TestDb, settings: Settings, saved: ?app.Saved) !void {
        h.arena = .init(testing.allocator);
        errdefer h.arena.deinit();
        try h.server.new(.{ .port = 0 }, h.arena.allocator());
        errdefer h.server.deinit();
        // Leak-checks every reply.
        h.server.reply_allocator = testing.allocator;
        try app.register(&h.server, settings, testing.io, testing.allocator, db.pool, saved);
        errdefer app.deinit();
        try h.server.bindListener();
        h.port = try h.server.boundPort();
        h.thread = try std.Thread.spawn(.{ .stack_size = app.loop_stack_size }, serve, .{&h.server});
    }

    fn serve(server: *app.Server) void {
        server.listen() catch |err| std.debug.print("test server stopped: {any}\n", .{err});
    }

    fn stop(h: *Harness) void {
        h.server.stop();
        h.thread.join();
        app.deinit();
        h.server.deinit();
        h.arena.deinit();
    }

    /// `headers` are extra header lines, each ending in CRLF.
    fn get(h: *Harness, path: []const u8, headers: []const u8) !Response {
        const request = try std.fmt.allocPrint(testing.allocator, "GET {s} HTTP/1.1\r\nHost: x\r\n{s}\r\n", .{ path, headers });
        defer testing.allocator.free(request);
        return h.roundTrip(request);
    }

    fn delete(h: *Harness, path: []const u8, headers: []const u8) !Response {
        const request = try std.fmt.allocPrint(testing.allocator, "DELETE {s} HTTP/1.1\r\nHost: x\r\n{s}Content-Length: 0\r\n\r\n", .{ path, headers });
        defer testing.allocator.free(request);
        return h.roundTrip(request);
    }

    fn post(h: *Harness, path: []const u8, headers: []const u8, body: []const u8) !Response {
        const request = try std.fmt.allocPrint(
            testing.allocator,
            "POST {s} HTTP/1.1\r\nHost: x\r\n{s}Content-Type: text/plain\r\nContent-Length: {d}\r\n\r\n{s}",
            .{ path, headers, body.len, body },
        );
        defer testing.allocator.free(request);
        return h.roundTrip(request);
    }

    /// Sends one request and reads one response. Caller frees with
    /// `Response.deinit`.
    fn roundTrip(h: *Harness, request: []const u8) !Response {
        const io = testing.io;
        const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(h.port) };
        const stream = try address.connect(io, .{ .mode = .stream });
        defer stream.close(io);
        var write_buf: [1024]u8 = undefined;
        var writer = stream.writer(io, &write_buf);
        try writer.interface.writeAll(request);
        try writer.interface.flush();
        return receive(stream);
    }
};

/// Reads one response, framed by its Content-Length. Caller frees with
/// `Response.deinit`.
fn receive(stream: std.Io.net.Stream) !Response {
    var read_buf: [64 * 1024]u8 = undefined;
    var reader = stream.reader(testing.io, &read_buf);
    var head: std.ArrayList(u8) = .empty;
    defer head.deinit(testing.allocator);
    while (!std.mem.endsWith(u8, head.items, "\r\n\r\n")) {
        try head.append(testing.allocator, try reader.interface.takeByte());
    }

    const length_header = "Content-Length: ";
    const at = std.mem.indexOf(u8, head.items, length_header) orelse return error.NoContentLength;
    const length_end = std.mem.indexOfPos(u8, head.items, at, "\r\n").?;
    const length = try std.fmt.parseInt(usize, head.items[at + length_header.len .. length_end], 10);
    return .{
        .head = try head.toOwnedSlice(testing.allocator),
        .body = try reader.interface.readAlloc(testing.allocator, length),
    };
}

const Response = struct {
    head: []u8,
    body: []u8,

    fn deinit(r: Response) void {
        testing.allocator.free(r.head);
        testing.allocator.free(r.body);
    }

    fn expectStatus(r: Response, comptime status: []const u8) !void {
        if (!std.mem.startsWith(u8, r.head, "HTTP/1.1 " ++ status)) {
            std.debug.print("expected {s}, got:\n{s}{s}\n", .{ status, r.head, r.body });
            return error.UnexpectedStatus;
        }
    }

    fn hasHeader(r: Response, comptime line: []const u8) bool {
        return std.mem.indexOf(u8, r.head, line ++ "\r\n") != null;
    }
};

const from_frontend = "Origin: " ++ origin ++ "\r\n";
const session_secret = "0123456789abcdef0123456789abcdef";

const open_settings: Settings = .{ .allowed_origin = origin, .database_url = "unused" };

/// Sign-in on, for ada only. Nothing here calls Google: the tests mint
/// sessions themselves.
const sign_in_settings: Settings = .{
    .allowed_origin = origin,
    .database_url = "unused",
    .google_client_id = "test-client",
    .google_client_secret = "test-secret",
    .session_secret = session_secret,
    .allowed_emails = "ada@example.com",
};

/// A `Cookie:` header line carrying a session for `email`, signed with
/// `secret`. Caller frees.
fn sessionCookie(email: []const u8, secret: []const u8) ![]u8 {
    const now = std.Io.Timestamp.now(testing.io, .real).toSeconds();
    const token = try JWT.encode(testing.allocator, .{ .alg = .HS256, .typ = "JWT" }, .{
        .sub = "1",
        .email = email,
        .name = "Someone",
        .iat = now,
        .exp = now + 3600,
    }, .{ .secret = secret });
    defer testing.allocator.free(token);
    return std.fmt.allocPrint(testing.allocator, "Cookie: keystone_session_token={s}\r\n", .{token});
}

/// The names in a `{"columns": [...]}` answer's rows whose first column is
/// `table`; for checking a catalog answer mentions ryven_probe.
fn rowsFor(arena: std.mem.Allocator, body: []const u8, table: []const u8) ![]const std.json.Value {
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, arena, body, .{});
    var found: std.ArrayList(std.json.Value) = .empty;
    for (parsed.object.get("rows").?.array.items) |row| {
        if (std.mem.eql(u8, row.array.items[0].string, table)) try found.append(arena, row);
    }
    return found.items;
}

test "GET / answers SUCCESS with credentialed CORS for the configured origin" {
    const db = try TestDb.open();
    defer db.close();
    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();

    const response = try h.get("/", from_frontend);
    defer response.deinit();

    try response.expectStatus("200");
    try testing.expectEqualStrings("SUCCESS", response.body);
    try testing.expect(response.hasHeader("Access-Control-Allow-Origin: " ++ origin));
    try testing.expect(response.hasHeader("Access-Control-Allow-Credentials: true"));
}

test "the schema lists each column of each public table, in order" {
    const db = try TestDb.open();
    defer db.close();
    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();

    const response = try h.get("/sql_schemas", from_frontend);
    defer response.deinit();
    try response.expectStatus("200");
    try testing.expect(response.hasHeader("Content-Type: application/json"));

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const rows = try rowsFor(arena.allocator(), response.body, "ryven_probe");
    try testing.expectEqual(@as(usize, 3), rows.len);
    const expected = [_][4][]const u8{
        .{ "id", "bigint", "NO", "nextval('ryven_probe_id_seq'::regclass)" },
        .{ "label", "text", "NO", "" },
        .{ "note", "text", "YES", "" },
    };
    // The primary key, for the row editor.
    for (rows, [_]bool{ true, false, false }) |row, primary| {
        try testing.expectEqual(primary, row.array.items[5].bool);
    }
    for (rows, expected) |row, want| {
        try testing.expectEqualStrings(want[0], row.array.items[1].string);
        try testing.expectEqualStrings(want[1], row.array.items[2].string);
        try testing.expectEqualStrings(want[2], row.array.items[3].string);
        switch (row.array.items[4]) {
            .null => try testing.expectEqualStrings("", want[3]),
            else => |default| try testing.expectEqualStrings(want[3], default.string),
        }
    }
}

test "the overview counts a table's columns, nullable columns and indexes" {
    const db = try TestDb.open();
    defer db.close();
    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();

    const response = try h.get("/dashboard/overview", from_frontend);
    defer response.deinit();
    try response.expectStatus("200");

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const rows = try rowsFor(arena.allocator(), response.body, "ryven_probe");
    try testing.expectEqual(@as(usize, 1), rows.len);
    const row = rows[0].array.items;
    // table_name, estimated_row_count, total_size, table_size, index_size,
    // column_count, nullable_columns, index_count, fk_count
    try testing.expectEqual(@as(i64, 3), row[5].integer);
    try testing.expectEqual(@as(i64, 1), row[6].integer);
    // The primary key's and the unique constraint's.
    try testing.expectEqual(@as(i64, 2), row[7].integer);
    try testing.expectEqual(std.json.Value.null, row[8]);
    try testing.expect(row[2].integer > 0);
}

test "without sign-in, only the frontend's origin reaches the database" {
    const db = try TestDb.open();
    defer db.close();
    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();

    for ([_][]const u8{ "", "Origin: http://evil.test\r\n", "Origin: " ++ origin ++ ".evil.test\r\n" }) |headers| {
        const response = try h.get("/sql_schemas", headers);
        defer response.deinit();
        try response.expectStatus("403");
    }
}

test "with sign-in, the database takes a session for an address on the allow-list" {
    const db = try TestDb.open();
    defer db.close();
    var h: Harness = undefined;
    try h.start(db, sign_in_settings);
    defer h.stop();

    {
        const response = try h.get("/sql_schemas", from_frontend);
        defer response.deinit();
        try response.expectStatus("401");
    }
    const ada = try sessionCookie("ada@example.com", session_secret);
    defer testing.allocator.free(ada);
    {
        const headers = try std.mem.concat(testing.allocator, u8, &.{ from_frontend, ada });
        defer testing.allocator.free(headers);
        const response = try h.get("/sql_schemas", headers);
        defer response.deinit();
        try response.expectStatus("200");
    }
    {
        // A same-origin GET carries no Origin.
        const response = try h.get("/sql_schemas", ada);
        defer response.deinit();
        try response.expectStatus("200");
    }
    {
        const headers = try std.mem.concat(testing.allocator, u8, &.{ "Origin: http://evil.test\r\n", ada });
        defer testing.allocator.free(headers);
        const response = try h.get("/sql_schemas", headers);
        defer response.deinit();
        try response.expectStatus("403");
    }
    {
        // Signed by us, but for an address no longer on the list.
        const eve = try sessionCookie("eve@example.com", session_secret);
        defer testing.allocator.free(eve);
        const response = try h.get("/sql_schemas", eve);
        defer response.deinit();
        try response.expectStatus("403");
    }
    {
        const forged = try sessionCookie("ada@example.com", "not-the-session-secret-not-it-at-all");
        defer testing.allocator.free(forged);
        const response = try h.get("/sql_schemas", forged);
        defer response.deinit();
        try response.expectStatus("401");
    }
}

test "the allow-list refuses a sign-in" {
    // `onSignIn` reads the registered settings.
    const db = try TestDb.open();
    defer db.close();
    var h: Harness = undefined;
    try h.start(db, sign_in_settings);
    defer h.stop();
    const user: KeyStone.SignedIn = .{ .provider = .google, .subject = "42", .email = "ada@example.com", .email_verified = true };

    const id = try app.onSignIn(testing.allocator, user);
    defer testing.allocator.free(id);
    try testing.expectEqualStrings("42", id);

    var eve = user;
    eve.email = "eve@example.com";
    try testing.expectError(error.NotAllowed, app.onSignIn(testing.allocator, eve));
    var unverified = user;
    unverified.email_verified = false;
    try testing.expectError(error.NotAllowed, app.onSignIn(testing.allocator, unverified));
}

test "values of every common type come back as the frontend reads them" {
    const db = try TestDb.open();
    defer db.close();
    var ran = try db.run(
        \\SELECT 1::int2 AS a, 2::int4, 3::int8, 1.5::float8, 'NaN'::float4, 12.50::numeric,
        \\  true, NULL::text, 'say "hi"'::text, '{"k": [1]}'::jsonb,
        \\  '1970-01-01 00:01:00+00'::timestamptz, '1970-01-02 00:00:00'::timestamp,
        \\  '2026-10-21'::date, '1 day 2 hours'::interval, '\x48656c6c6f'::bytea,
        \\  'a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11'::uuid, ARRAY[1, 2]
    , quick);
    defer ran.deinit();
    try testing.expectEqual(@as(u16, 200), ran.status);
    try testing.expect(std.mem.startsWith(u8, ran.body, "{\"columns\":[{\"name\":\"a\",\"type\":\"smallint\",\"oid\":21},"));
    const row_start = std.mem.indexOf(u8, ran.body, "\"rows\":").?;
    try testing.expectEqualStrings(
        \\"rows":[[1,2,3,1.5,"NaN","12.50",true,null,"say \"hi\"",{"k": [1]},"60","86400","2026-10-21","P1DT2H","SGVsbG8=","a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11","{1,2}"]],"command":"SELECT 1","truncated":false}
    , ran.body[row_start..]);
}

test "several statements answer with the last one" {
    const db = try TestDb.open();
    defer db.close();
    {
        var ran = try db.run("SELECT 1; UPDATE ryven_probe SET note = 'n' WHERE label = 'a'", quick);
        defer ran.deinit();
        try testing.expectEqualStrings(
            \\{"columns":[],"rows":[],"command":"UPDATE 1","truncated":false}
        , ran.body);
    }
    {
        var ran = try db.run("UPDATE ryven_probe SET note = NULL; SELECT label FROM ryven_probe ORDER BY label", quick);
        defer ran.deinit();
        try testing.expectEqualStrings(
            \\{"columns":[{"name":"label","type":"text","oid":25}],"rows":[["a"],["b"],["c"]],"command":"SELECT 3","truncated":false}
        , ran.body);
    }
    {
        var ran = try db.run("  ", quick);
        defer ran.deinit();
        try testing.expectEqualStrings(
            \\{"columns":[],"rows":[],"command":"","truncated":false}
        , ran.body);
    }
}

test "a Postgres error answers with its fields and a status for its class" {
    const db = try TestDb.open();
    defer db.close();
    {
        var ran = try db.run("INSERT INTO ryven_probe (label) VALUES ('a')", quick);
        defer ran.deinit();
        try testing.expectEqual(@as(u16, 409), ran.status);
        const err = (try ran.json()).object;
        try testing.expectEqualStrings("23505", err.get("code").?.string);
        try testing.expectEqualStrings("ERROR", err.get("severity").?.string);
        try testing.expectEqualStrings("ryven_probe_label_key", err.get("constraint").?.string);
    }
    {
        var ran = try db.run("INSERT INTO ryven_probe (note) VALUES ('x')", quick);
        defer ran.deinit();
        try testing.expectEqual(@as(u16, 422), ran.status);
    }
    {
        var ran = try db.run("SELECT * FROM no_such_table", quick);
        defer ran.deinit();
        try testing.expectEqual(@as(u16, 400), ran.status);
        const err = (try ran.json()).object;
        try testing.expectEqualStrings("42P01", err.get("code").?.string);
        try testing.expectEqualStrings("15", err.get("position").?.string);
    }
    {
        // Postgres stops at the first error; the statement after it never runs.
        var ran = try db.run("SELECT 1/0; DELETE FROM ryven_probe", quick);
        defer ran.deinit();
        try testing.expectEqual(@as(u16, 400), ran.status);
        var count = try db.run("SELECT count(*) FROM ryven_probe", quick);
        defer count.deinit();
        try testing.expect(std.mem.indexOf(u8, count.body, "[[3]]") != null);
    }
    {
        var ran = try db.run("SELECT 1\x00; DELETE FROM ryven_probe", quick);
        defer ran.deinit();
        try testing.expectEqual(@as(u16, 400), ran.status);
    }
}

test "a statement over the timeout is cancelled" {
    const db = try TestDb.open();
    defer db.close();
    var ran = try db.run("SELECT pg_sleep(5)", .{ .statement_timeout_ms = 100 });
    defer ran.deinit();
    try testing.expectEqual(@as(u16, 400), ran.status);
    try testing.expectEqualStrings("57014", (try ran.json()).object.get("code").?.string);
}

test "rows past the limit are dropped and the answer says so" {
    const db = try TestDb.open();
    defer db.close();
    var ran = try db.run("SELECT generate_series(1, 5)", .{ .statement_timeout_ms = 5_000, .max_rows = 2 });
    defer ran.deinit();
    try testing.expectEqualStrings(
        \\{"columns":[{"name":"generate_series","type":"integer","oid":23}],"rows":[[1],[2]],"command":"SELECT 5","truncated":true}
    , ran.body);
}

test "nothing a query sets on a pooled connection outlives it" {
    const db = try TestDb.open();
    defer db.close();
    // The pool has two connections; four rounds reuse both.
    for (0..4) |_| {
        var ran = try db.run(
            \\SET statement_timeout = 0; SET search_path = nowhere;
            \\CREATE TEMP TABLE IF NOT EXISTS ryven_leak (x int); PREPARE ryven_leak AS SELECT 1
        , quick);
        defer ran.deinit();
        try testing.expectEqual(@as(u16, 200), ran.status);

        var check = try db.run("SHOW statement_timeout; SELECT current_setting('search_path')", quick);
        defer check.deinit();
        try testing.expect(std.mem.indexOf(u8, check.body, "[[\"\\\"$user\\\", public\"]]") != null);
    }
    for (0..4) |_| {
        var ran = try db.run("SHOW statement_timeout", quick);
        defer ran.deinit();
        try testing.expect(std.mem.indexOf(u8, ran.body, "[[\"5s\"]]") != null);
    }
}

test "an open transaction or a COPY does not break the next query" {
    const db = try TestDb.open();
    defer db.close();
    {
        var ran = try db.run("BEGIN; DELETE FROM ryven_probe", quick);
        defer ran.deinit();
        try testing.expectEqual(@as(u16, 200), ran.status);
    }
    {
        var ran = try db.run("COPY ryven_probe (label) FROM STDIN", quick);
        defer ran.deinit();
        try testing.expectEqual(@as(u16, 400), ran.status);
    }
    for (0..3) |_| {
        // The DELETE was never committed.
        var ran = try db.run("SELECT count(*) FROM ryven_probe", quick);
        defer ran.deinit();
        try testing.expect(std.mem.indexOf(u8, ran.body, "[[3]]") != null);
    }
}

test "POST /sql_raw runs the body and answers with its rows" {
    const db = try TestDb.open();
    defer db.close();
    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();

    const response = try h.post("/sql_raw", from_frontend, "SELECT label FROM ryven_probe ORDER BY label DESC LIMIT 1");
    defer response.deinit();
    try response.expectStatus("200");
    try testing.expectEqualStrings(
        \\{"columns":[{"name":"label","type":"text","oid":25}],"rows":[["c"]],"command":"SELECT 1","truncated":false}
    , response.body);
}

test "the SQL routes refuse an empty body, a foreign origin and no session" {
    const db = try TestDb.open();
    defer db.close();
    {
        var h: Harness = undefined;
        try h.start(db, open_settings);
        defer h.stop();
        for ([_][]const u8{ "/sql_raw", "/sql_explain" }) |path| {
            const empty = try h.post(path, from_frontend, " \n");
            defer empty.deinit();
            try empty.expectStatus("400");

            const foreign = try h.post(path, "Origin: http://evil.test\r\n", "DELETE FROM ryven_probe");
            defer foreign.deinit();
            try foreign.expectStatus("403");
            const anonymous = try h.post(path, "", "DELETE FROM ryven_probe");
            defer anonymous.deinit();
            try anonymous.expectStatus("403");
        }
    }
    {
        var h: Harness = undefined;
        try h.start(db, sign_in_settings);
        defer h.stop();
        for ([_][]const u8{ "/sql_raw", "/sql_explain" }) |path| {
            const response = try h.post(path, from_frontend, "DELETE FROM ryven_probe");
            defer response.deinit();
            try response.expectStatus("401");
        }
    }
    var count = try db.run("SELECT count(*) FROM ryven_probe", quick);
    defer count.deinit();
    try testing.expect(std.mem.indexOf(u8, count.body, "[[3]]") != null);
}

test "POST /sql_explain shows the plan and undoes what it ran" {
    const db = try TestDb.open();
    defer db.close();
    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();

    {
        const response = try h.post("/sql_explain", from_frontend, "DELETE FROM ryven_probe");
        defer response.deinit();
        try response.expectStatus("200");
        const parsed = try std.json.parseFromSlice(struct { lines: []const []const u8 }, testing.allocator, response.body, .{});
        defer parsed.deinit();
        try testing.expect(parsed.value.lines.len > 1);
        try testing.expect(std.mem.startsWith(u8, parsed.value.lines[0], "Delete on ryven_probe"));
        try testing.expect(std.mem.indexOf(u8, response.body, "actual time=") != null);
    }
    {
        const response = try h.post("/sql_explain", from_frontend, "SELEC 1");
        defer response.deinit();
        try response.expectStatus("400");
    }
    // Both connections, so neither kept the DELETE.
    for (0..2) |_| {
        const response = try h.post("/sql_raw", from_frontend, "SELECT count(*) FROM ryven_probe");
        defer response.deinit();
        try testing.expect(std.mem.indexOf(u8, response.body, "[[3]]") != null);
    }
}

test "read-only mode refuses writes, explained ones too" {
    const db = try TestDb.open();
    defer db.close();
    var settings = open_settings;
    settings.read_only = true;
    var h: Harness = undefined;
    try h.start(db, settings);
    defer h.stop();

    for ([_][]const u8{ "/sql_raw", "/sql_explain" }) |path| {
        const response = try h.post(path, from_frontend, "DELETE FROM ryven_probe");
        defer response.deinit();
        try response.expectStatus("400");
        try testing.expect(std.mem.indexOf(u8, response.body, "\"code\":\"25006\"") != null);
    }
    const read = try h.post("/sql_raw", from_frontend, "SELECT count(*) FROM ryven_probe");
    defer read.deinit();
    try read.expectStatus("200");
    try testing.expect(std.mem.indexOf(u8, read.body, "[[3]]") != null);
}

/// reverb-errors' tables, with two groups as an app's backend records them:
/// a trap in `main.save` and a JS error. Returns the trap's group id.
fn seedErrors(db: TestDb) ![36]u8 {
    _ = try db.pool.exec("DROP TABLE IF EXISTS trace_events, stack_frames, error_reports, error_groups", .{});
    try errors.migrate(db.pool);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const trap = try errors.record(db.pool, arena.allocator(), .{
        .args = "{\"draft\":7}",
        .wasmError = .{
            .type = "RuntimeError",
            .message = "unreachable",
            .is_wasm_trap = true,
            .crash_site = .{ .function = "main.save", .file = "src/main.zig", .line = 41, .frame_type = "wasm" },
            .user_stack = &.{.{ .function = "main.save", .file = "src/main.zig", .line = 41, .frame_type = "wasm" }},
        },
        .events = &.{.{ .timestamp = 1_771_446_261_000_000, .event_type = "click", .element_id = "save" }},
        .timestamp = 1_771_446_261_500_000,
        .route = "/drafts",
        .request_context = .{ .method = "POST", .url = "/api/drafts/7", .status_code = 500, .body = "{\"title\":\"x\"}", .elapsed_ms = 41 },
    });
    _ = try errors.record(db.pool, arena.allocator(), .{
        .wasmError = .{ .type = "TypeError", .message = "x is not a function" },
        .timestamp = 1_771_446_262_000_000,
    });
    return trap.group_id;
}

/// `/errors/groups/<id><suffix>`, in `buf`.
fn groupPath(buf: *[128]u8, id: *const [36]u8, suffix: []const u8) []const u8 {
    return std.fmt.bufPrint(buf, "/errors/groups/{s}{s}", .{ id, suffix }) catch unreachable;
}

fn bodyHas(r: Response, needle: []const u8) !void {
    if (std.mem.indexOf(u8, r.body, needle) == null) {
        std.debug.print("expected {s} in: {s}\n", .{ needle, r.body });
        return error.TestExpectedEqual;
    }
}

test "the /errors routes read reverb-errors' tables" {
    const db = try TestDb.open();
    defer db.close();
    const id = try seedErrors(db);
    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();

    const groups = try h.get("/errors/groups", from_frontend);
    defer groups.deinit();
    try groups.expectStatus("200");
    var buf: [128]u8 = undefined;
    try bodyHas(groups, try std.fmt.bufPrint(&buf, "\"id\":\"{s}\"", .{&id}));
    try bodyHas(groups, "\"crash_function\":\"main.save\"");
    try bodyHas(groups, "\"error_type\":\"TypeError\"");

    const frames = try h.get(groupPath(&buf, &id, "/frames"), from_frontend);
    defer frames.deinit();
    try frames.expectStatus("200");
    try bodyHas(frames, "\"function_name\":\"main.save\"");

    const events = try h.get(groupPath(&buf, &id, "/events"), from_frontend);
    defer events.deinit();
    try events.expectStatus("200");
    try bodyHas(events, "\"event_type\":\"click\"");

    const args = try h.get(groupPath(&buf, &id, "/args"), from_frontend);
    defer args.deinit();
    try args.expectStatus("200");
    try testing.expectEqualStrings("{\"draft\": 7}", args.body);

    const series = try h.get("/errors/timeseries", from_frontend);
    defer series.deinit();
    try series.expectStatus("200");
    try bodyHas(series, "\"hour_epoch\"");

    for ([_][]const u8{ "/errors/groups/nope/frames", "/errors/groups/" ++ @as([36]u8, @splat('x')) ++ "/events" }) |path| {
        const bad = try h.get(path, from_frontend);
        defer bad.deinit();
        try bad.expectStatus("400");
    }
}

test "an error group's request comes back as it was reported, or null" {
    const db = try TestDb.open();
    defer db.close();
    const id = try seedErrors(db);
    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();
    var buf: [128]u8 = undefined;
    const with = try h.get(groupPath(&buf, &id, "/request"), from_frontend);
    defer with.deinit();
    try with.expectStatus("200");
    try bodyHas(with, "\"method\" : \"POST\"");
    try bodyHas(with, "\"url\" : \"/api/drafts/7\"");
    try bodyHas(with, "\"status_code\" : 500");
    const bad = try h.get("/errors/groups/not-a-uuid-not-a-uuid-not-a-uuid-xxxx/request", from_frontend);
    defer bad.deinit();
    try bad.expectStatus("400");
}

test "an error group's paths: each way its reports reached the crash, the most taken first" {
    const db = try TestDb.open();
    defer db.close();
    const id = try seedErrors(db);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    // The same crash twice more from another caller, a library frame
    // between that is left out.
    for (0..2) |i| {
        _ = try errors.record(db.pool, arena.allocator(), .{
            .wasmError = .{
                .type = "RuntimeError",
                .message = "unreachable",
                .is_wasm_trap = true,
                .crash_site = .{ .function = "main.save", .file = "src/main.zig", .line = 41, .frame_type = "wasm" },
                .user_stack = &.{
                    .{ .function = "main.save", .file = "src/main.zig", .line = 41, .frame_type = "wasm" },
                    .{ .function = "vapor.tick", .file = "lib/vapor/timer.zig", .line = 9, .frame_type = "wasm" },
                    .{ .function = "main.autosave", .file = "src/main.zig", .line = 88, .frame_type = "wasm" },
                },
            },
            .timestamp = 1_771_446_263_000_000 + @as(i64, @intCast(i)),
        });
    }
    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();
    var buf: [128]u8 = undefined;
    const paths = try h.get(groupPath(&buf, &id, "/paths"), from_frontend);
    defer paths.deinit();
    try paths.expectStatus("200");
    const autosave = std.mem.indexOf(u8, paths.body, "\"function\": \"main.autosave\"") orelse {
        std.debug.print("no autosave path in: {s}\n", .{paths.body});
        return error.TestExpectedEqual;
    };
    try testing.expect(std.mem.indexOf(u8, paths.body, "vapor.tick") == null);
    // Two reports came by autosave, one by the first; the most taken first.
    const second = std.mem.lastIndexOf(u8, paths.body, "\"frames\"").?;
    try testing.expect(autosave < second);
    try bodyHas(paths, "\"count\":2");
    try bodyHas(paths, "\"count\":1");
    const bad = try h.get("/errors/groups/nope/paths", from_frontend);
    defer bad.deinit();
    try bad.expectStatus("400");
}

test "the /errors routes resolve, ignore and delete groups" {
    const db = try TestDb.open();
    defer db.close();
    const id = try seedErrors(db);
    var buf: [128]u8 = undefined;
    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();

    const ignored = try h.post(groupPath(&buf, &id, "/status?status=ignored"), from_frontend, "");
    defer ignored.deinit();
    try ignored.expectStatus("200");
    const bad_status = try h.post(groupPath(&buf, &id, "/status?status=fixed"), from_frontend, "");
    defer bad_status.deinit();
    try bad_status.expectStatus("400");
    const unknown = try h.post("/errors/groups/00000000-0000-0000-0000-000000000000/status?status=resolved", from_frontend, "");
    defer unknown.deinit();
    try unknown.expectStatus("404");

    const resolved = try h.post(groupPath(&buf, &id, "/status?status=resolved"), from_frontend, "");
    defer resolved.deinit();
    try resolved.expectStatus("200");
    // Not a group id: the static route, not `/errors/groups/:id`.
    const cleared = try h.delete("/errors/groups/resolved", from_frontend);
    defer cleared.deinit();
    try cleared.expectStatus("200");
    try testing.expectEqualStrings("{\"deleted\":1}", cleared.body);

    var row = (try db.pool.row("SELECT id::text FROM error_groups", .{})).?;
    const left = try testing.allocator.dupe(u8, try row.get([]const u8, 0));
    defer testing.allocator.free(left);
    try row.deinit();
    const path = try std.fmt.allocPrint(testing.allocator, "/errors/groups/{s}", .{left});
    defer testing.allocator.free(path);
    const deleted = try h.delete(path, from_frontend);
    defer deleted.deinit();
    try deleted.expectStatus("200");
    const again = try h.delete(path, from_frontend);
    defer again.deinit();
    try again.expectStatus("404");
    var count = (try db.pool.row("SELECT count(*) FROM error_reports", .{})).?;
    defer count.deinit() catch {};
    try testing.expectEqual(0, try count.get(i64, 0));
}

test "the /errors routes are behind the gate, and read-only mode keeps them read-only" {
    const db = try TestDb.open();
    defer db.close();
    const id = try seedErrors(db);
    var buf: [128]u8 = undefined;
    {
        var h: Harness = undefined;
        try h.start(db, open_settings);
        defer h.stop();
        const foreign = try h.get("/errors/groups", "Origin: http://evil.test\r\n");
        defer foreign.deinit();
        try foreign.expectStatus("403");
        const foreign_delete = try h.delete("/errors/groups/resolved", "Origin: http://evil.test\r\n");
        defer foreign_delete.deinit();
        try foreign_delete.expectStatus("403");
    }
    {
        var settings = open_settings;
        settings.read_only = true;
        var h: Harness = undefined;
        try h.start(db, settings);
        defer h.stop();
        const write = try h.post(groupPath(&buf, &id, "/status?status=resolved"), from_frontend, "");
        defer write.deinit();
        try write.expectStatus("403");
        const delete_all = try h.delete("/errors/groups/resolved", from_frontend);
        defer delete_all.deinit();
        try delete_all.expectStatus("403");
        const read = try h.get("/errors/groups", from_frontend);
        defer read.deinit();
        try read.expectStatus("200");
        try bodyHas(read, "\"status\":\"unresolved\"");
    }
}

test "the /errors routes read the tables whatever an earlier query set" {
    const db = try TestDb.open();
    defer db.close();
    _ = try seedErrors(db);
    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();
    // A setting outlives the query that made it until the next reset; on
    // both pooled connections.
    for (0..2) |_| {
        const poison = try h.post("/sql_raw", from_frontend, "SET search_path TO pg_catalog");
        defer poison.deinit();
        try poison.expectStatus("200");
    }
    for (0..2) |_| {
        const groups = try h.get("/errors/groups", from_frontend);
        defer groups.deinit();
        try groups.expectStatus("200");
        try bodyHas(groups, "main.save");
    }
}

test "the /errors routes answer empty lists before the app has recorded anything" {
    const db = try TestDb.open();
    defer db.close();
    _ = try db.pool.exec("DROP TABLE IF EXISTS trace_events, stack_frames, error_reports, error_groups", .{});
    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();
    const groups = try h.get("/errors/groups", from_frontend);
    defer groups.deinit();
    try groups.expectStatus("200");
    try testing.expectEqualStrings("[]", groups.body);
}

/// An answer's rows, each as its columns by name.
fn namedRows(arena: std.mem.Allocator, body: []const u8) ![]std.json.ObjectMap {
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, arena, body, .{});
    const columns = parsed.object.get("columns").?.array.items;
    const rows = parsed.object.get("rows").?.array.items;
    const named = try arena.alloc(std.json.ObjectMap, rows.len);
    for (rows, named) |row, *out| {
        out.* = .empty;
        for (columns, row.array.items) |column, value| try out.put(arena, column.object.get("name").?.string, value);
    }
    return named;
}

test "the database stats name the database and count what is in it" {
    const db = try TestDb.open();
    defer db.close();
    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();

    const response = try h.get("/stats/database", from_frontend);
    defer response.deinit();
    try response.expectStatus("200");
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const rows = try namedRows(arena.allocator(), response.body);
    try testing.expectEqual(@as(usize, 1), rows.len);
    const row = rows[0];
    try testing.expect(row.get("database").?.string.len > 0);
    try testing.expect(std.ascii.isDigit(row.get("version").?.string[0]));
    try testing.expect(row.get("size_bytes").?.integer > 0);
    try testing.expect(row.get("max_connections").?.integer > 0);
    // ryven_probe at least.
    try testing.expect(row.get("tables").?.integer >= 1);
    try testing.expect(row.get("uptime_seconds").?.integer >= 0);
    // The totals and the archive the overview shows on its first load.
    try testing.expect(row.get("rows_read").?.integer >= 0);
    try testing.expect(row.get("rows_written").?.integer >= 0);
    try testing.expect(row.get("archive_mode").?.string.len > 0);
    try testing.expect(row.get("archive_failures").?.integer >= 0);
}

test "the activity stats show another session and leave the dashboard's own out" {
    const db = try TestDb.open();
    defer db.close();
    // Held, so it sits idle under its own name while the route runs on the
    // pool's other connection.
    const other = try db.pool.acquire();
    defer db.pool.release(other);
    _ = try other.exec("SET application_name = 'ryven_probe_session'", .{});

    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();
    const response = try h.get("/stats/activity", from_frontend);
    defer response.deinit();
    try response.expectStatus("200");

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var seen = false;
    for (try namedRows(arena.allocator(), response.body)) |row| {
        const name = row.get("application_name").?.string;
        try testing.expect(!std.mem.eql(u8, name, "ryven"));
        // Its own query, running as it reads the list.
        try testing.expect(std.mem.indexOf(u8, row.get("query").?.string, "pg_stat_activity") == null);
        if (std.mem.eql(u8, name, "ryven_probe_session")) {
            seen = true;
            try testing.expectEqualStrings("idle", row.get("state").?.string);
        }
    }
    try testing.expect(seen);
}

/// Connections of their own, beside the harness's pool: a test that holds
/// a lock and waits on it needs more than the pool's two.
fn otherPool(size: u16) !*pg.Pool {
    var env = try testing.environ.createMap(testing.allocator);
    defer env.deinit();
    const uri = try std.Uri.parse(env.get("TEST_DATABASE_URL") orelse default_test_database_url);
    return pg.Pool.initUri(testing.io, testing.allocator, uri, .{ .size = size });
}

fn backendPid(conn: *pg.Conn) !i32 {
    var row = (try conn.row("SELECT pg_backend_pid()", .{})) orelse return error.NothingReturned;
    defer row.deinit() catch {};
    return row.get(i32, 0);
}

/// Waits on `ryven_probe`'s lock, as `ryven_probe_waiter`, until cancelled.
fn waitOnProbe(pool: *pg.Pool) void {
    const conn = pool.acquire() catch return;
    defer pool.release(conn);
    _ = conn.exec("SET application_name = 'ryven_probe_waiter'", .{}) catch return;
    _ = conn.exec("SELECT count(*) FROM ryven_probe", .{}) catch {};
}

fn sessionRow(rows: []std.json.ObjectMap, name: []const u8) ?std.json.ObjectMap {
    for (rows) |row| {
        if (std.mem.eql(u8, row.get("application_name").?.string, name)) return row;
    }
    return null;
}

test "the sessions show who blocks whom, and cancel and terminate only another session here" {
    const db = try TestDb.open();
    defer db.close();
    const others = try otherPool(3);
    defer others.deinit();

    const holder = try others.acquire();
    defer others.release(holder);
    _ = try holder.exec("SET application_name = 'ryven_probe_holder'", .{});
    _ = try holder.exec("BEGIN", .{});
    _ = try holder.exec("LOCK TABLE ryven_probe IN ACCESS EXCLUSIVE MODE", .{});
    const holder_pid = try backendPid(holder);

    const waiter = try std.Thread.spawn(.{}, waitOnProbe, .{others});

    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var buf: [64]u8 = undefined;

    // Until the waiter is waiting.
    var waiter_pid: i64 = 0;
    for (0..100) |attempt| {
        if (attempt > 0) _ = try db.pool.exec("SELECT pg_sleep(0.05)", .{});
        const response = try h.get("/stats/sessions", from_frontend);
        defer response.deinit();
        try response.expectStatus("200");
        const rows = try namedRows(arena.allocator(), response.body);
        const row = sessionRow(rows, "ryven_probe_waiter") orelse continue;
        if (row.get("blocked_by").?.string.len == 0) continue;
        try testing.expectEqualStrings(try std.fmt.bufPrint(&buf, "{d}", .{holder_pid}), row.get("blocked_by").?.string);
        try testing.expect(std.mem.indexOf(u8, row.get("waiting_for").?.string, "ryven_probe") != null);
        const blocker = sessionRow(rows, "ryven_probe_holder").?;
        try testing.expectEqual(@as(i64, 1), blocker.get("blocking").?.integer);
        try testing.expect(blocker.get("transaction_seconds").?.integer >= 0);
        // The blocker first.
        try testing.expectEqualStrings("ryven_probe_holder", rows[0].get("application_name").?.string);
        // Not the dashboard's own.
        try testing.expect(sessionRow(rows, "ryven") == null);
        waiter_pid = row.get("pid").?.integer;
        break;
    }
    try testing.expect(waiter_pid != 0);

    // Cancelling the waiter's statement ends its wait.
    const cancel = try h.post(try std.fmt.bufPrint(&buf, "/stats/sessions/{d}/cancel", .{waiter_pid}), from_frontend, "");
    defer cancel.deinit();
    try cancel.expectStatus("200");
    try bodyHas(cancel, "[[true]]");
    waiter.join();
    _ = try holder.exec("ROLLBACK", .{});

    // A pid that is not another session here signals nothing.
    const missing = try h.post("/stats/sessions/1/terminate", from_frontend, "");
    defer missing.deinit();
    try missing.expectStatus("200");
    try bodyHas(missing, "\"rows\":[]");
    const bad = try h.post("/stats/sessions/abc/cancel", from_frontend, "");
    defer bad.deinit();
    try bad.expectStatus("400");

    // Terminating closes an idle session.
    const idle = try others.acquire();
    defer others.release(idle);
    _ = try idle.exec("SET application_name = 'ryven_probe_idle'", .{});
    const idle_pid = try backendPid(idle);
    const terminate = try h.post(try std.fmt.bufPrint(&buf, "/stats/sessions/{d}/terminate", .{idle_pid}), from_frontend, "");
    defer terminate.deinit();
    try terminate.expectStatus("200");
    try bodyHas(terminate, "[[true]]");
}

/// Updates row 1 of `ryven_probe` as `name`, waiting for its lock until
/// cancelled.
fn updateProbeRow(pool: *pg.Pool, name: []const u8) void {
    const conn = pool.acquire() catch return;
    defer pool.release(conn);
    var buf: [96]u8 = undefined;
    _ = conn.exec(std.fmt.bufPrint(&buf, "SET application_name = '{s}'", .{name}) catch return, .{}) catch return;
    _ = conn.exec("UPDATE ryven_probe SET note = 'waited' WHERE id = 1", .{}) catch {};
}

/// Builds an index on `ryven_probe` concurrently, which waits for the
/// transactions writing to it first, until they end.
fn buildIndexOnProbe(pool: *pg.Pool) void {
    const conn = pool.acquire() catch return;
    defer pool.release(conn);
    _ = conn.exec("CREATE INDEX CONCURRENTLY ryven_probe_note ON ryven_probe (note)", .{}) catch {};
}

test "the progress shows an index being built, with its phase, while it waits" {
    const db = try TestDb.open();
    defer db.close();
    const others = try otherPool(2);
    defer others.deinit();

    // A transaction writing to the table holds the build in its first
    // wait, where it shows in pg_stat_progress_create_index.
    const writer = try others.acquire();
    defer others.release(writer);
    _ = try writer.exec("BEGIN", .{});
    _ = try writer.exec("INSERT INTO ryven_probe (label) VALUES ('d')", .{});
    const builder = try std.Thread.spawn(.{}, buildIndexOnProbe, .{others});

    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    var seen = false;
    for (0..100) |attempt| {
        if (attempt > 0) _ = try db.pool.exec("SELECT pg_sleep(0.05)", .{});
        const response = try h.get("/stats/progress", from_frontend);
        defer response.deinit();
        try response.expectStatus("200");
        const rows = try namedRows(arena.allocator(), response.body);
        if (rows.len == 0) continue;
        try testing.expectEqualStrings("CREATE INDEX CONCURRENTLY", rows[0].get("command").?.string);
        try testing.expectEqualStrings("ryven_probe", rows[0].get("relation").?.string);
        try testing.expect(std.mem.startsWith(u8, rows[0].get("phase").?.string, "waiting for writers"));
        try testing.expectEqual(false, rows[0].get("automatic").?.bool);
        seen = true;
        break;
    }
    _ = try writer.exec("ROLLBACK", .{});
    builder.join();
    try testing.expect(seen);
}

test "the sessions list the head of a lock chain first, before one that waits and blocks" {
    const db = try TestDb.open();
    defer db.close();
    const others = try otherPool(3);
    defer others.deinit();
    const holder = try others.acquire();
    defer others.release(holder);
    _ = try holder.exec("SET application_name = 'ryven_chain_head'", .{});
    _ = try holder.exec("BEGIN", .{});
    _ = try holder.exec("UPDATE ryven_probe SET note = 'held' WHERE id = 1", .{});

    // The first waits on the head; the second on the first, for the row.
    const first = try std.Thread.spawn(.{}, updateProbeRow, .{ others, "ryven_chain_middle" });
    _ = try db.pool.exec("SELECT pg_sleep(0.3)", .{});
    const second = try std.Thread.spawn(.{}, updateProbeRow, .{ others, "ryven_chain_tail" });

    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var buf: [64]u8 = undefined;
    var pids: [2]i64 = .{ 0, 0 };
    var checked = false;
    for (0..100) |attempt| {
        if (attempt > 0) _ = try db.pool.exec("SELECT pg_sleep(0.05)", .{});
        const response = try h.get("/stats/sessions", from_frontend);
        defer response.deinit();
        const rows = try namedRows(arena.allocator(), response.body);
        const middle = sessionRow(rows, "ryven_chain_middle") orelse continue;
        const tail = sessionRow(rows, "ryven_chain_tail") orelse continue;
        if (middle.get("blocked_by").?.string.len == 0 or tail.get("blocked_by").?.string.len == 0) continue;
        // The middle blocks as much as the head, and waits too.
        try testing.expectEqual(@as(i64, 1), middle.get("blocking").?.integer);
        try testing.expectEqualStrings("ryven_chain_head", rows[0].get("application_name").?.string);
        pids = .{ middle.get("pid").?.integer, tail.get("pid").?.integer };
        checked = true;
        break;
    }
    for (pids) |pid| {
        if (pid == 0) continue;
        const cancel = try h.post(try std.fmt.bufPrint(&buf, "/stats/sessions/{d}/cancel", .{pid}), from_frontend, "");
        cancel.deinit();
    }
    first.join();
    second.join();
    _ = try holder.exec("ROLLBACK", .{});
    try testing.expect(checked);
}

test "the WAL page: this server's archiving, its replicas, and its slots with what each holds" {
    const db = try TestDb.open();
    defer db.close();
    _ = db.pool.exec("SELECT pg_drop_replication_slot('ryven_probe_slot') FROM pg_replication_slots WHERE slot_name = 'ryven_probe_slot'", .{}) catch {};
    _ = try db.pool.exec("SELECT pg_create_physical_replication_slot('ryven_probe_slot', true)", .{});
    defer _ = db.pool.exec("SELECT pg_drop_replication_slot('ryven_probe_slot')", .{}) catch {};

    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();

    const wal = try h.get("/stats/wal", from_frontend);
    defer wal.deinit();
    try wal.expectStatus("200");
    const rows = try namedRows(arena.allocator(), wal.body);
    try testing.expectEqual(@as(usize, 1), rows.len);
    const w = rows[0];
    try testing.expect(!w.get("in_recovery").?.bool);
    try testing.expect(w.get("wal_level").?.string.len > 0);
    try testing.expect(w.get("archive_mode").?.string.len > 0);
    // The tests connect as a superuser, a member of pg_monitor: the WAL
    // directory is listed.
    try testing.expect(w.get("can_monitor").?.bool);
    try testing.expect(w.get("wal_bytes").?.integer > 0);
    try testing.expect(w.get("wal_files").?.integer > 0);

    // No replica streams from the test database.
    const replicas = try h.get("/stats/replicas", from_frontend);
    defer replicas.deinit();
    try replicas.expectStatus("200");

    const slots = try h.get("/stats/slots", from_frontend);
    defer slots.deinit();
    try slots.expectStatus("200");
    var probe: ?std.json.ObjectMap = null;
    for (try namedRows(arena.allocator(), slots.body)) |row| {
        if (std.mem.eql(u8, row.get("name").?.string, "ryven_probe_slot")) probe = row;
    }
    const p = probe.?;
    try testing.expectEqualStrings("physical", p.get("type").?.string);
    try testing.expect(!p.get("active").?.bool);
    try testing.expect(p.get("retained_bytes").?.integer >= 0);
}

test "the WAL page asks nothing of a role without pg_monitor that it may not have" {
    const db = try TestDb.open();
    defer db.close();
    _ = db.pool.exec("DROP ROLE IF EXISTS ryven_probe_plain", .{}) catch {};
    _ = try db.pool.exec("CREATE ROLE ryven_probe_plain NOLOGIN", .{});
    defer _ = db.pool.exec("DROP ROLE IF EXISTS ryven_probe_plain", .{}) catch {};
    // As that role, the listing of the WAL directory is skipped, not refused.
    const conn = try db.pool.acquire();
    defer db.pool.release(conn);
    _ = try conn.exec("SET ROLE ryven_probe_plain", .{});
    defer _ = conn.exec("RESET ROLE", .{}) catch {};
    var row = (try conn.row(catalog.wal, .{})).?;
    defer row.deinit() catch {};
    try testing.expect(!try row.get(bool, 15));
    try testing.expectEqual(@as(?i64, null), try row.get(?i64, 16));
}

test "doctor says what ryven can see of a database, without its password, and counts what to fix" {
    const db = try TestDb.open();
    defer db.close();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    const fixes = try cli.doctor(&out.writer, arena.allocator(), db.pool, .{
        .database_url = "postgres://postgres:se-cret@127.0.0.1:54330/ryven_test",
        .connection_name = "sandbox",
        .read_only = true,
    });
    const text = out.written();
    try testing.expect(std.mem.startsWith(u8, text, "sandbox: postgres://postgres@127.0.0.1:54330/ryven_test\n"));
    try testing.expect(std.mem.indexOf(u8, text, "se-cret") == null);
    try testing.expect(std.mem.indexOf(u8, text, "  ok    connected to ") != null);
    try testing.expect(std.mem.indexOf(u8, text, "  ok    read-only (READ_ONLY=1)") != null);
    try testing.expectEqual(std.mem.count(u8, text, "\n  fix   "), fixes);
}

test "the roles say what each may do, and which tables it can read and write" {
    const db = try TestDb.open();
    defer db.close();
    _ = try db.pool.exec("DROP ROLE IF EXISTS ryven_probe_reader", .{});
    _ = try db.pool.exec("CREATE ROLE ryven_probe_reader NOLOGIN", .{});
    defer _ = db.pool.exec("DROP OWNED BY ryven_probe_reader; DROP ROLE IF EXISTS ryven_probe_reader", .{}) catch {};
    _ = try db.pool.exec("GRANT SELECT ON ryven_probe TO ryven_probe_reader", .{});

    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();
    const response = try h.get("/stats/roles", from_frontend);
    defer response.deinit();
    try response.expectStatus("200");
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var reader: ?std.json.ObjectMap = null;
    var current = false;
    for (try namedRows(arena.allocator(), response.body)) |row| {
        const name = row.get("name").?.string;
        try testing.expect(!std.mem.startsWith(u8, name, "pg_"));
        if (row.get("is_current").?.bool) current = true;
        if (std.mem.eql(u8, name, "ryven_probe_reader")) reader = row;
    }
    try testing.expect(current);
    const r = reader.?;
    try testing.expect(!r.get("can_login").?.bool);
    try testing.expect(!r.get("superuser").?.bool);
    try testing.expect(r.get("tables_read").?.integer >= 1);
    try testing.expectEqual(@as(i64, 0), r.get("tables_written").?.integer);
    try testing.expectEqual(@as(i64, 0), r.get("tables_owned").?.integer);
}

test "the extensions list what is installed first, and what the dashboard may make" {
    const db = try TestDb.open();
    defer db.close();
    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();
    const response = try h.get("/stats/extensions", from_frontend);
    defer response.deinit();
    try response.expectStatus("200");
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var seen_available = false;
    var plpgsql: ?std.json.ObjectMap = null;
    var earthdistance: ?std.json.ObjectMap = null;
    for (try namedRows(arena.allocator(), response.body)) |row| {
        const installed = row.get("installed").?.bool;
        // Installed ones first.
        if (installed) try testing.expect(!seen_available) else seen_available = true;
        const name = row.get("name").?.string;
        if (std.mem.eql(u8, name, "plpgsql")) plpgsql = row;
        if (std.mem.eql(u8, name, "earthdistance")) earthdistance = row;
    }
    try testing.expect(seen_available);
    const p = plpgsql.?;
    try testing.expect(p.get("installed").?.bool);
    try testing.expectEqualStrings("pg_catalog", p.get("schema").?.string);
    // The tests connect as a superuser.
    try testing.expect(p.get("can_drop").?.bool);
    const e = earthdistance.?;
    try testing.expectEqualStrings("cube", e.get("requires").?.string);
    try testing.expect(e.get("can_create").?.bool);
}

test "read-only mode refuses to cancel or terminate a session, and the connection says so" {
    const db = try TestDb.open();
    defer db.close();
    var settings = open_settings;
    settings.read_only = true;
    var h: Harness = undefined;
    try h.start(db, settings);
    defer h.stop();
    for ([_][]const u8{ "/stats/sessions/1/cancel", "/stats/sessions/1/terminate" }) |path| {
        const response = try h.post(path, from_frontend, "");
        defer response.deinit();
        try response.expectStatus("403");
        const foreign = try h.post(path, "Origin: http://evil.test\r\n", "");
        defer foreign.deinit();
        try foreign.expectStatus("403");
    }
    const connection = try h.get("/stats/connection", from_frontend);
    defer connection.deinit();
    try bodyHas(connection, "\"read_only\":true");
}

test "the table stats count a table's rows and scans" {
    const db = try TestDb.open();
    defer db.close();
    // The counters are flushed by the backend that did the work; ANALYZE
    // sets the live row count at once.
    _ = try db.pool.exec("ANALYZE ryven_probe", .{});
    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();

    const response = try h.get("/stats/tables", from_frontend);
    defer response.deinit();
    try response.expectStatus("200");
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for (try namedRows(arena.allocator(), response.body)) |row| {
        if (!std.mem.eql(u8, row.get("table_name").?.string, "ryven_probe")) continue;
        try testing.expectEqualStrings("public", row.get("schema").?.string);
        try testing.expectEqual(@as(i64, 3), row.get("live_rows").?.integer);
        try testing.expect(row.get("total_size").?.integer > 0);
        try testing.expect(row.get("seconds_since_analyze").?.integer >= 0);
        try testing.expectEqual(std.json.Value.null, row.get("seconds_since_vacuum").?);
        return;
    }
    return error.ProbeTableMissing;
}

test "the query stats answer 42P01 when pg_stat_statements is not installed" {
    const db = try TestDb.open();
    defer db.close();
    var installed = try db.run("SELECT count(*) FROM pg_extension WHERE extname = 'pg_stat_statements'", quick);
    defer installed.deinit();
    if (std.mem.indexOf(u8, installed.body, "[[0]]") == null) return error.SkipZigTest;

    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();
    const response = try h.get("/stats/queries", from_frontend);
    defer response.deinit();
    try response.expectStatus("400");
    try bodyHas(response, "\"code\":\"42P01\"");
}

test "the advisors find a foreign key without an index and a table without a primary key" {
    const db = try TestDb.open();
    defer db.close();
    _ = try db.pool.exec("DROP TABLE IF EXISTS ryven_advised, ryven_unkeyed", .{});
    _ = try db.pool.exec("CREATE TABLE ryven_advised (id bigserial PRIMARY KEY, probe_id bigint REFERENCES ryven_probe)", .{});
    _ = try db.pool.exec("CREATE TABLE ryven_unkeyed (note text)", .{});
    defer _ = db.pool.exec("DROP TABLE IF EXISTS ryven_advised, ryven_unkeyed", .{}) catch {};

    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();
    const response = try h.get("/stats/advisors", from_frontend);
    defer response.deinit();
    try response.expectStatus("200");

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var foreign_key = false;
    var primary_key = false;
    for (try namedRows(arena.allocator(), response.body)) |row| {
        const check = row.get("check").?.string;
        const object = row.get("object").?.string;
        if (std.mem.eql(u8, check, "unindexed_foreign_key") and std.mem.eql(u8, object, "public.ryven_advised")) {
            foreign_key = true;
            try testing.expectEqualStrings("warning", row.get("level").?.string);
            try testing.expectEqualStrings("CREATE INDEX CONCURRENTLY ON public.ryven_advised (probe_id);", row.get("fix").?.string);
        }
        if (std.mem.eql(u8, check, "no_primary_key") and std.mem.eql(u8, object, "public.ryven_unkeyed")) {
            primary_key = true;
            try testing.expectEqual(std.json.Value.null, row.get("fix").?);
        }
        // The probe table has its key and no foreign key.
        try testing.expect(!std.mem.eql(u8, object, "public.ryven_probe"));
    }
    try testing.expect(foreign_key);
    try testing.expect(primary_key);
}

test "the statements leave the dashboard's own out, or answer 42P01 without pg_stat_statements" {
    const db = try TestDb.open();
    defer db.close();
    var installed = try db.run("SELECT count(*) FROM pg_extension WHERE extname = 'pg_stat_statements'", quick);
    defer installed.deinit();

    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();
    // The overview's own reads, tagged, so there is something to leave out.
    const own = try h.get("/stats/database", from_frontend);
    own.deinit();

    // By calls: the session settings every query brings are the most
    // called, so they would lead the list if they were in it.
    const response = try h.get("/stats/statements?order=calls", from_frontend);
    defer response.deinit();
    if (std.mem.indexOf(u8, installed.body, "[[0]]") != null) {
        try response.expectStatus("400");
        try bodyHas(response, "\"code\":\"42P01\"");
        return;
    }
    try response.expectStatus("200");
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var previous: i64 = std.math.maxInt(i64);
    for (try namedRows(arena.allocator(), response.body)) |row| {
        const text = row.get("query").?.string;
        try testing.expect(!std.mem.startsWith(u8, text, "/* ryven */"));
        try testing.expect(!std.ascii.startsWithIgnoreCase(text, "SET "));
        try testing.expect(!std.ascii.startsWithIgnoreCase(text, "DISCARD"));
        const calls = row.get("calls").?.integer;
        try testing.expect(calls <= previous);
        previous = calls;
    }
}

test "the statements refuse an order they do not know" {
    const db = try TestDb.open();
    defer db.close();
    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();
    const response = try h.get("/stats/statements?order=query;DROP", from_frontend);
    defer response.deinit();
    try response.expectStatus("400");
}

test "the dashboard switches to the config file's other connections, each with its own settings" {
    const db = try TestDb.open();
    defer db.close();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var env = try testing.environ.createMap(testing.allocator);
    defer env.deinit();
    const url = env.get("TEST_DATABASE_URL") orelse default_test_database_url;

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "config", .data = try std.fmt.allocPrint(a,
        \\[local]
        \\DATABASE_URL={s}
        \\
        \\[reader]
        \\DATABASE_URL={s}
        \\READ_ONLY=1
        \\
        \\[nowhere]
        \\DATABASE_URL=postgres://nobody:se-cret@127.0.0.1:1/none
        \\
        \\[broken]
        \\DATABASE_URL=not a url
        \\
    , .{ url, url }) });
    const base: std.process.Environ.Map = .init(a);
    var settings = open_settings;
    settings.connection_name = "local";
    var h: Harness = undefined;
    try h.startSaved(db, settings, .{ .config_path = try std.fmt.allocPrint(a, ".zig-cache/tmp/{s}/config", .{tmp.sub_path}), .base_env = &base });
    defer h.stop();

    const Listed = struct { connections: []const struct { name: ?[]const u8, url: []const u8, current: bool } };
    {
        const response = try h.get("/connections", from_frontend);
        defer response.deinit();
        try response.expectStatus("200");
        try testing.expect(std.mem.indexOf(u8, response.body, "se-cret") == null);
        const listed = try std.json.parseFromSliceLeaky(Listed, a, response.body, .{});
        try testing.expectEqual(4, listed.connections.len);
        try testing.expectEqualStrings("local", listed.connections[0].name.?);
        try testing.expect(listed.connections[0].current);
        try testing.expectEqualStrings("reader", listed.connections[1].name.?);
        try testing.expect(!listed.connections[1].current);
        try testing.expectEqualStrings("postgres://nobody@127.0.0.1:1/none", listed.connections[2].url);
    }

    // The reader's own READ_ONLY comes with it.
    {
        const response = try h.post("/connections/use", from_frontend, "reader");
        defer response.deinit();
        try response.expectStatus("200");
        try bodyHas(response, "\"read_only\":true");
        try bodyHas(response, "\"name\":\"reader\"");
    }
    {
        const response = try h.get("/stats/connection", from_frontend);
        defer response.deinit();
        try bodyHas(response, "\"name\":\"reader\"");
        const write = try h.post("/sql_raw", from_frontend, "CREATE TABLE ryven_switch_probe (x int)");
        defer write.deinit();
        try bodyHas(write, "25006");
        const signal = try h.post("/stats/sessions/1/cancel", from_frontend, "");
        defer signal.deinit();
        try signal.expectStatus("403");
    }

    // One it cannot open, or does not know, leaves the reader shown.
    {
        const response = try h.post("/connections/use", from_frontend, "broken");
        defer response.deinit();
        try response.expectStatus("502");
        try bodyHas(response, "broken has no DATABASE_URL");
        const unknown = try h.post("/connections/use", from_frontend, "elsewhere");
        defer unknown.deinit();
        try unknown.expectStatus("404");
        const foreign = try h.post("/connections/use", "Origin: http://evil.test\r\n", "local");
        defer foreign.deinit();
        try foreign.expectStatus("403");
        const still = try h.get("/stats/connection", from_frontend);
        defer still.deinit();
        try bodyHas(still, "\"name\":\"reader\"");
    }

    // Back to the first, writable again.
    {
        const response = try h.post("/connections/use", from_frontend, "local");
        defer response.deinit();
        try response.expectStatus("200");
        try bodyHas(response, "\"read_only\":false");
        const listed = try h.get("/connections", from_frontend);
        defer listed.deinit();
        const parsed = try std.json.parseFromSliceLeaky(Listed, a, listed.body, .{});
        try testing.expect(parsed.connections[0].current);
    }
}

test "the stats are behind the gate" {
    const db = try TestDb.open();
    defer db.close();
    var h: Harness = undefined;
    try h.start(db, open_settings);
    defer h.stop();
    for ([_][]const u8{ "/stats/database", "/stats/activity", "/stats/tables", "/stats/queries", "/stats/history", "/stats/connection", "/stats/advisors", "/stats/statements", "/stats/sessions", "/stats/progress", "/connections", "/stats/roles", "/stats/extensions", "/stats/wal", "/stats/replicas", "/stats/slots" }) |path| {
        const response = try h.get(path, "Origin: http://evil.test\r\n");
        defer response.deinit();
        try response.expectStatus("403");
    }
}

test "the history keeps the rates between two readings" {
    const db = try TestDb.open();
    defer db.close();
    var history: History = .{ .io = testing.io, .db = db.pool, .statement_timeout_ms = 5_000, .allocator = testing.allocator };
    defer history.deinit();
    try history.sample();
    // A reading alone is no rate.
    const empty = try history.json(testing.allocator, .hour);
    defer testing.allocator.free(empty);
    try testing.expectEqualStrings("{\"interval_seconds\":10,\"samples\":[]}", empty);

    for (0..20) |_| _ = try db.pool.exec("SELECT 1", .{});
    try history.sample();
    const body = try history.json(testing.allocator, .hour);
    defer testing.allocator.free(body);
    const Parsed = struct { samples: []const struct { seconds_ago: i64, commits_per_second: f64, connections: i64 } };
    const parsed = try std.json.parseFromSlice(Parsed, testing.allocator, body, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    try testing.expectEqual(1, parsed.value.samples.len);
    try testing.expectEqual(0, parsed.value.samples[0].seconds_ago);
    // Postgres counts a backend's commits once it reports them, at the
    // latest when idle, so only that some were counted is certain.
    try testing.expect(parsed.value.samples[0].commits_per_second >= 0);
    try testing.expect(parsed.value.samples[0].connections >= 0);
}

test "/stats/history answers the samples, and /stats/connection the database without its password" {
    const db = try TestDb.open();
    defer db.close();
    var settings = open_settings;
    settings.database_url = "postgres://alice:s3cret@db.example:5433/shop?sslmode=disable";
    // From the config file's [shop-eu]: the dashboard's name for it.
    settings.connection_name = "shop-eu";
    var h: Harness = undefined;
    try h.start(db, settings);
    defer h.stop();

    const history = try h.get("/stats/history", from_frontend);
    defer history.deinit();
    try history.expectStatus("200");
    try bodyHas(history, "\"interval_seconds\":10,\"samples\":[");
    const week = try h.get("/stats/history?range=week", from_frontend);
    defer week.deinit();
    try bodyHas(week, "\"interval_seconds\":1680,\"samples\":[");
    const unknown = try h.get("/stats/history?range=year", from_frontend);
    defer unknown.deinit();
    try unknown.expectStatus("400");

    const connection = try h.get("/stats/connection", from_frontend);
    defer connection.deinit();
    try connection.expectStatus("200");
    try bodyHas(connection, "{\"url\":\"postgres://alice@db.example:5433/shop\",\"read_only\":false,\"name\":\"shop-eu\"}");
    try testing.expect(std.mem.indexOf(u8, connection.body, "s3cret") == null);
}
