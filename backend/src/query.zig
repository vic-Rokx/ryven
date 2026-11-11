//! Runs SQL text and answers with the JSON the frontend parses.
//!
//! The SQL goes over Postgres's simple query protocol rather than pg.zig's
//! prepared statements: the text may hold several statements, and every
//! value comes back as text, whatever its type, where prepared statements
//! return binary that pg.zig can decode only for the types it knows.
//!
//! A success is `{"columns": [{"name", "type", "oid"}], "rows": [[...]],
//! "command": "SELECT 2", "truncated": false}`, for the last statement, or
//! for `explain` the plan as `{"lines": ["..."]}`. A failure is Postgres's
//! error as `{"code", "severity", "message", ...}`.
const std = @import("std");
const Allocator = std.mem.Allocator;
const pg = @import("pg_orm").pg;

pub const Options = struct {
    /// Postgres cancels a statement that runs longer.
    statement_timeout_ms: u32,
    /// Rows past this are read and dropped, and `truncated` is set.
    max_rows: usize = 1000,
    /// Transactions are read-only unless the SQL itself says otherwise. A
    /// guard against mistakes, not a boundary: the SQL can turn it off.
    /// Only the role in `DATABASE_URL` can enforce read-only.
    read_only: bool = false,
    /// Runs `EXPLAIN (ANALYZE)` on the SQL, in a transaction that is rolled
    /// back, so explaining a `DELETE` deletes nothing.
    explain: bool = false,
};

pub const Answer = struct {
    status: u16,
    /// JSON, allocated from the arena `run` was given.
    body: []const u8,
};

/// Sets a pooled connection up for a query: whatever an earlier query set
/// on it (settings, temporary tables, prepared statements, a role, a
/// `search_path`) goes first, then this backend's session settings. The
/// connection is named `ryven`, so the activity stats can leave it out.
pub fn reset(conn: *pg.Conn, options: Options) !void {
    try conn.execIgnoringState("DISCARD ALL");
    var session_buf: [256]u8 = undefined;
    // ISO dates in UTC and ISO 8601 intervals are the forms `writeValue`
    // converts.
    try conn.execIgnoringState(try std.fmt.bufPrint(&session_buf,
        \\SET statement_timeout = {d}; SET TimeZone = 'UTC'; SET DateStyle = 'ISO, YMD';
        \\SET IntervalStyle = 'iso_8601'; SET bytea_output = 'hex';
        \\SET application_name = 'ryven'; SET default_transaction_read_only = {s}
    , .{ options.statement_timeout_ms, if (options.read_only) "on" else "off" }));
}

/// Runs `sql` on a connection from `pool`. Blocks until Postgres answers,
/// so call it from a worker, never the event loop.
pub fn run(pool: *pg.Pool, arena: Allocator, sql: []const u8, options: Options) !Answer {
    // The Query message ends the text at the first NUL.
    if (std.mem.indexOfScalar(u8, sql, 0) != null) {
        return .{ .status = 400, .body = "{\"code\":\"\",\"severity\":\"ERROR\",\"message\":\"the query contains a NUL byte\"}" };
    }
    const conn = try pool.acquire();
    // A connection left mid-transaction or broken is not idle; the pool
    // replaces it rather than reuse it.
    defer pool.release(conn);
    try reset(conn, options);

    if (!options.explain) {
        try sendQuery(conn, "", sql);
        const ran = try collect(conn, arena, options.max_rows);
        return .{ .status = ran.status, .body = try resultJson(arena, ran) };
    }
    try conn.execIgnoringState("BEGIN");
    try sendQuery(conn, "EXPLAIN (ANALYZE) ", sql);
    const ran = try collect(conn, arena, options.max_rows);
    // Also ends a transaction the explained statement aborted.
    try conn.execIgnoringState("ROLLBACK");
    return .{ .status = ran.status, .body = try linesJson(arena, ran) };
}

/// Sends `prefix` and `sql` as one Query message.
fn sendQuery(conn: *pg.Conn, prefix: []const u8, sql: []const u8) !void {
    var head: [5]u8 = undefined;
    head[0] = 'Q';
    std.mem.writeInt(u32, head[1..5], @intCast(4 + prefix.len + sql.len + 1), .big);
    try conn.write(&head);
    try conn.write(prefix);
    try conn.write(sql);
    try conn.write(&.{0});
}

const Column = struct {
    name: []const u8,
    oid: i32,
};

/// The rows of one statement, as text; null is SQL NULL.
const Statement = struct {
    columns: []Column = &.{},
    rows: std.ArrayList([]?[]const u8) = .empty,
    truncated: bool = false,
};

/// What a query string came to: the last statement, or the error.
const Ran = struct {
    status: u16 = 200,
    /// Set on an error, and then the answer.
    error_json: ?[]const u8 = null,
    last: Statement = .{},
    command: []const u8 = "",
};

/// Reads every message up to ReadyForQuery, keeping the last statement's
/// rows, or the error. Postgres stops at an error, so there is at most one.
fn collect(conn: *pg.Conn, arena: Allocator, max_rows: usize) !Ran {
    var ran: Ran = .{};
    var current: ?Statement = null;

    while (true) {
        const msg = conn.read() catch |err| switch (err) {
            // Postgres still sends ReadyForQuery after an error.
            error.PG => {
                const pg_err = conn.err.?;
                ran.status = statusFor(pg_err.code);
                ran.error_json = try errorJson(arena, pg_err);
                continue;
            },
            else => return err,
        };
        switch (msg.type) {
            // RowDescription: a statement that returns rows starts.
            'T' => current = .{ .columns = try readColumns(arena, msg.data) },
            // DataRow.
            'D' => if (current) |*statement| {
                if (statement.rows.items.len < max_rows) {
                    try statement.rows.append(arena, try readRow(arena, msg.data, statement.columns.len));
                } else statement.truncated = true;
            },
            // CommandComplete, and an empty query: a statement ended.
            'C', 'I' => {
                ran.command = if (msg.type == 'C') try arena.dupe(u8, std.mem.sliceTo(msg.data, 0)) else "";
                ran.last = current orelse .{};
                current = null;
            },
            // COPY FROM STDIN would wait for data this endpoint has no way
            // to send, so it is refused; Postgres answers with an error.
            'G' => try copyFail(conn, "COPY FROM STDIN is not supported here"),
            'Z' => break,
            // COPY TO STDOUT's data, notifications: nothing to show.
            else => {},
        }
    }

    return ran;
}

fn copyFail(conn: *pg.Conn, reason: []const u8) !void {
    var head: [5]u8 = undefined;
    head[0] = 'f';
    std.mem.writeInt(u32, head[1..5], @intCast(4 + reason.len + 1), .big);
    try conn.write(&head);
    try conn.write(reason);
    try conn.write(&.{0});
}

/// Unique violations are conflicts, other integrity violations are
/// unprocessable, and Postgres's own trouble (connections, resources, its
/// internals) is the server's error. Anything else is the query's fault.
fn statusFor(code: []const u8) u16 {
    if (std.mem.eql(u8, code, "23505")) return 409;
    if (std.mem.startsWith(u8, code, "23")) return 422;
    for ([_][]const u8{ "08", "53", "58", "XX" }) |class| {
        if (std.mem.startsWith(u8, code, class)) return 500;
    }
    return 400;
}

fn errorJson(arena: Allocator, pg_err: pg.Error) ![]const u8 {
    const Shown = struct {
        code: []const u8,
        severity: []const u8,
        message: []const u8,
        detail: ?[]const u8,
        hint: ?[]const u8,
        table: ?[]const u8,
        constraint: ?[]const u8,
        schema: ?[]const u8,
        column: ?[]const u8,
        /// Where in the query text, counted in characters from 1.
        position: ?[]const u8,
    };
    return std.json.Stringify.valueAlloc(arena, Shown{
        .code = pg_err.code,
        .severity = pg_err.severity,
        .message = pg_err.message,
        .detail = pg_err.detail,
        .hint = pg_err.hint,
        .table = pg_err.table,
        .constraint = pg_err.constraint,
        .schema = pg_err.schema,
        .column = pg_err.column,
        .position = pg_err.position,
    }, .{ .emit_null_optional_fields = false });
}

const Cursor = struct {
    data: []const u8,
    pos: usize = 0,

    fn int(c: *Cursor, comptime T: type) !T {
        const size = @sizeOf(T);
        if (c.pos + size > c.data.len) return error.MalformedMessage;
        defer c.pos += size;
        return std.mem.readInt(T, c.data[c.pos..][0..size], .big);
    }

    fn bytes(c: *Cursor, len: usize) ![]const u8 {
        if (c.pos + len > c.data.len) return error.MalformedMessage;
        defer c.pos += len;
        return c.data[c.pos..][0..len];
    }

    fn cString(c: *Cursor) ![]const u8 {
        const end = std.mem.indexOfScalarPos(u8, c.data, c.pos, 0) orelse return error.MalformedMessage;
        defer c.pos = end + 1;
        return c.data[c.pos..end];
    }
};

fn readColumns(arena: Allocator, data: []const u8) ![]Column {
    var c: Cursor = .{ .data = data };
    const columns = try arena.alloc(Column, try c.int(u16));
    for (columns) |*column| {
        column.name = try arena.dupe(u8, try c.cString());
        _ = try c.bytes(4 + 2); // table oid, column number
        column.oid = try c.int(i32);
        _ = try c.bytes(2 + 4 + 2); // type size, modifier, format
    }
    return columns;
}

fn readRow(arena: Allocator, data: []const u8, column_count: usize) ![]?[]const u8 {
    var c: Cursor = .{ .data = data };
    if (try c.int(u16) != column_count) return error.MalformedMessage;
    const values = try arena.alloc(?[]const u8, column_count);
    for (values) |*value| {
        const len = try c.int(i32);
        value.* = if (len < 0) null else try arena.dupe(u8, try c.bytes(@intCast(len)));
    }
    return values;
}

const Oid = struct {
    const bool_ = 16;
    const bytea = 17;
    const int8 = 20;
    const int2 = 21;
    const int4 = 23;
    const oid = 26;
    const json = 114;
    const float4 = 700;
    const float8 = 701;
    const date = 1082;
    const time = 1083;
    const timestamp = 1114;
    const timestamptz = 1184;
    const interval = 1186;
    const numeric = 1700;
    const uuid = 2950;
    const jsonb = 3802;
};

/// The names the frontend's `Oid.typeName` uses, plus a few it shows as
/// text.
fn typeName(oid: i32) []const u8 {
    return switch (oid) {
        Oid.bool_ => "boolean",
        Oid.bytea => "bytea",
        Oid.int8 => "bigint",
        Oid.int2 => "smallint",
        Oid.int4 => "integer",
        Oid.oid => "oid",
        Oid.json => "json",
        Oid.float4 => "real",
        Oid.float8 => "double precision",
        Oid.date => "date",
        Oid.time => "time",
        Oid.timestamp => "timestamp",
        Oid.timestamptz => "timestamptz",
        Oid.interval => "interval",
        Oid.numeric => "numeric",
        Oid.uuid => "uuid",
        Oid.jsonb => "jsonb",
        18, 19, 25, 1042, 1043 => "text",
        else => "unknown",
    };
}

fn resultJson(arena: Allocator, ran: Ran) ![]const u8 {
    if (ran.error_json) |body| return body;
    const statement = ran.last;
    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    try w.writeAll("{\"columns\":[");
    for (statement.columns, 0..) |column, i| {
        if (i > 0) try w.writeByte(',');
        try w.writeAll("{\"name\":");
        try std.json.Stringify.encodeJsonString(column.name, .{}, w);
        try w.print(",\"type\":\"{s}\",\"oid\":{d}}}", .{ typeName(column.oid), column.oid });
    }
    try w.writeAll("],\"rows\":[");
    for (statement.rows.items, 0..) |row, i| {
        if (i > 0) try w.writeByte(',');
        try w.writeByte('[');
        for (row, statement.columns, 0..) |value, column, j| {
            if (j > 0) try w.writeByte(',');
            try writeValue(w, column.oid, value);
        }
        try w.writeByte(']');
    }
    try w.writeAll("],\"command\":");
    try std.json.Stringify.encodeJsonString(ran.command, .{}, w);
    try w.print(",\"truncated\":{}}}", .{statement.truncated});
    return out.written();
}

/// EXPLAIN's one-column rows as `{"lines": [...]}`.
fn linesJson(arena: Allocator, ran: Ran) ![]const u8 {
    if (ran.error_json) |body| return body;
    var lines: std.ArrayList([]const u8) = .empty;
    for (ran.last.rows.items) |row| {
        if (row.len > 0) if (row[0]) |line| try lines.append(arena, line);
    }
    return std.json.Stringify.valueAlloc(arena, .{ .lines = lines.items }, .{});
}

/// One value, from Postgres's text form, as the frontend reads it:
/// numbers and booleans as JSON ones, JSON as itself, timestamps as Unix
/// seconds in a string, bytea as base64, and everything else as a string.
fn writeValue(w: *std.Io.Writer, oid: i32, value: ?[]const u8) !void {
    const text = value orelse return w.writeAll("null");
    switch (oid) {
        Oid.bool_ => return w.writeAll(if (std.mem.eql(u8, text, "t")) "true" else "false"),
        Oid.int2, Oid.int4, Oid.int8, Oid.oid => return w.writeAll(text),
        // NaN and Infinity are not JSON numbers.
        Oid.float4, Oid.float8 => if (std.ascii.isDigit(text[text.len - 1])) return w.writeAll(text),
        Oid.json, Oid.jsonb => return w.writeAll(text),
        Oid.timestamp, Oid.timestamptz => if (unixSeconds(text)) |seconds| return w.print("\"{d}\"", .{seconds}),
        Oid.bytea => if (std.mem.startsWith(u8, text, "\\x")) {
            try w.writeByte('"');
            try writeHexAsBase64(w, text[2..]);
            return w.writeByte('"');
        },
        else => {},
    }
    try std.json.Stringify.encodeJsonString(text, .{}, w);
}

/// `2026-10-21 12:34:56.789+00` (or without the offset) as seconds since
/// 1970, or null for what is not in that form: `infinity`, BC dates.
fn unixSeconds(text: []const u8) ?i64 {
    var c: Cursor = .{ .data = text };
    const year = digits(&c, '-') orelse return null;
    const month = digits(&c, '-') orelse return null;
    const day = digits(&c, ' ') orelse return null;
    const hour = digits(&c, ':') orelse return null;
    const minute = digits(&c, ':') orelse return null;
    const second_end = std.mem.indexOfAnyPos(u8, text, c.pos, ".+- ") orelse text.len;
    const second = std.fmt.parseInt(i64, text[c.pos..second_end], 10) catch return null;
    var rest = text[second_end..];
    if (std.mem.startsWith(u8, rest, ".")) {
        const end = std.mem.indexOfAny(u8, rest, "+- ") orelse rest.len;
        rest = rest[end..];
    }
    var offset: i64 = 0;
    if (rest.len > 0) {
        const sign: i64 = switch (rest[0]) {
            '+' => 1,
            '-' => -1,
            else => return null,
        };
        var parts = std.mem.splitScalar(u8, rest[1..], ':');
        var scale: i64 = 3600;
        while (parts.next()) |part| : (scale = @divExact(scale, 60)) {
            if (scale == 0) return null;
            offset += scale * (std.fmt.parseInt(i64, part, 10) catch return null);
        }
        offset *= sign;
    }
    if (month < 1 or month > 12 or day < 1 or day > 31) return null;
    return daysFromCivil(year, month, day) * 86400 + hour * 3600 + minute * 60 + second - offset;
}

/// Reads a decimal number up to `end`, and skips `end`.
fn digits(c: *Cursor, end: u8) ?i64 {
    const stop = std.mem.indexOfScalarPos(u8, c.data, c.pos, end) orelse return null;
    defer c.pos = stop + 1;
    return std.fmt.parseInt(i64, c.data[c.pos..stop], 10) catch null;
}

/// Days from 1970-01-01 to a date in the proleptic Gregorian calendar
/// (Howard Hinnant's `days_from_civil`).
fn daysFromCivil(year: i64, month: i64, day: i64) i64 {
    const y = if (month <= 2) year - 1 else year;
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const mp = @mod(month + 9, 12);
    const doy = @divFloor(153 * mp + 2, 5) + day - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

fn writeHexAsBase64(w: *std.Io.Writer, hex: []const u8) !void {
    const encoder = std.base64.standard.Encoder;
    var raw: [48]u8 = undefined;
    var encoded: [64]u8 = undefined;
    var at: usize = 0;
    // Whole 3-byte groups per chunk, so only the last chunk is padded.
    while (at < hex.len) {
        const take = @min(hex.len - at, raw.len * 2);
        const bytes = std.fmt.hexToBytes(&raw, hex[at..][0..take]) catch return error.MalformedMessage;
        try w.writeAll(encoder.encode(&encoded, bytes));
        at += take;
    }
}

test "timestamps in ISO form become Unix seconds" {
    try std.testing.expectEqual(@as(?i64, 0), unixSeconds("1970-01-01 00:00:00"));
    try std.testing.expectEqual(@as(?i64, 0), unixSeconds("1970-01-01 00:00:00+00"));
    try std.testing.expectEqual(@as(?i64, 1792586096), unixSeconds("2026-10-21 12:34:56.789+00"));
    try std.testing.expectEqual(@as(?i64, 1792586096), unixSeconds("2026-10-21 14:34:56+02"));
    try std.testing.expectEqual(@as(?i64, 1792586096), unixSeconds("2026-10-21 07:04:56.5-05:30"));
    try std.testing.expectEqual(@as(?i64, -86400), unixSeconds("1969-12-31 00:00:00"));
    try std.testing.expectEqual(@as(?i64, 951782400), unixSeconds("2000-02-29 00:00:00"));
    try std.testing.expectEqual(@as(?i64, null), unixSeconds("infinity"));
    try std.testing.expectEqual(@as(?i64, null), unixSeconds("0044-03-15 00:00:00 BC"));
}

test "values are written as the frontend reads them" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    const w = &out.writer;
    const cases = [_]struct { oid: i32, text: ?[]const u8, json: []const u8 }{
        .{ .oid = Oid.int4, .text = null, .json = "null" },
        .{ .oid = Oid.bool_, .text = "t", .json = "true" },
        .{ .oid = Oid.bool_, .text = "f", .json = "false" },
        .{ .oid = Oid.int8, .text = "-9223372036854775808", .json = "-9223372036854775808" },
        .{ .oid = Oid.float8, .text = "1.5e-07", .json = "1.5e-07" },
        .{ .oid = Oid.float8, .text = "NaN", .json = "\"NaN\"" },
        .{ .oid = Oid.float4, .text = "-Infinity", .json = "\"-Infinity\"" },
        .{ .oid = Oid.numeric, .text = "12.50", .json = "\"12.50\"" },
        .{ .oid = Oid.jsonb, .text = "{\"a\": [1]}", .json = "{\"a\": [1]}" },
        .{ .oid = Oid.timestamptz, .text = "1970-01-01 00:01:00+00", .json = "\"60\"" },
        .{ .oid = Oid.timestamp, .text = "infinity", .json = "\"infinity\"" },
        .{ .oid = Oid.bytea, .text = "\\x48656c6c6f", .json = "\"SGVsbG8=\"" },
        .{ .oid = Oid.bytea, .text = "\\x", .json = "\"\"" },
        .{ .oid = Oid.interval, .text = "P1DT2H", .json = "\"P1DT2H\"" },
        .{ .oid = 25, .text = "say \"hi\"\n\\", .json = "\"say \\\"hi\\\"\\n\\\\\"" },
    };
    for (cases) |case| {
        out.clearRetainingCapacity();
        try writeValue(w, case.oid, case.text);
        try std.testing.expectEqualStrings(case.json, out.written());
    }
}

test "bytea longer than one chunk is one base64 string" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    var raw: [100]u8 = undefined;
    for (&raw, 0..) |*b, i| b.* = @intCast(i);
    var hex_buf: [200]u8 = undefined;
    const hex = std.fmt.bufPrint(&hex_buf, "{x}", .{&raw}) catch unreachable;
    try writeHexAsBase64(&out.writer, hex);

    var expected: [std.base64.standard.Encoder.calcSize(100)]u8 = undefined;
    try std.testing.expectEqualStrings(std.base64.standard.Encoder.encode(&expected, &raw), out.written());
}

test "error codes map to statuses" {
    try std.testing.expectEqual(@as(u16, 409), statusFor("23505"));
    try std.testing.expectEqual(@as(u16, 422), statusFor("23503"));
    try std.testing.expectEqual(@as(u16, 422), statusFor("23502"));
    try std.testing.expectEqual(@as(u16, 400), statusFor("42601"));
    try std.testing.expectEqual(@as(u16, 400), statusFor("42P01"));
    try std.testing.expectEqual(@as(u16, 400), statusFor("57014"));
    try std.testing.expectEqual(@as(u16, 500), statusFor("08006"));
    try std.testing.expectEqual(@as(u16, 500), statusFor("XX000"));
}
