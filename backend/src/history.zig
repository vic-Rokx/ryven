//! The last hour of the database's activity, for the overview's charts.
//!
//! Postgres keeps running totals (commits, rows read, blocks from disk)
//! and no history, so a thread reads them every `interval_seconds` and
//! keeps the rates between readings. The charts then start full when the
//! page opens, not empty.
//!
//! `GET /stats/history` is `{"interval_seconds": 10, "samples": [...]}`,
//! the oldest first; each sample is a `Sample` with `seconds_ago` set.
const std = @import("std");
const Io = std.Io;
const pg = @import("pg_orm").pg;
const query = @import("query.zig");

pub const interval_seconds = 10;
/// An hour of samples.
pub const capacity = 3600 / interval_seconds;

/// This database's totals at one moment. The dashboard's own connections
/// (`application_name = 'ryven'`) are left out of the counts.
pub const totals_sql = @import("catalog.zig").tag ++
    \\SELECT
    \\  d.xact_commit, d.xact_rollback, d.blks_read, d.blks_hit,
    \\  d.tup_returned, d.tup_inserted, d.tup_updated, d.tup_deleted,
    \\  d.deadlocks, d.temp_bytes,
    \\  a.connections, a.active,
    \\  (SELECT count(*) FROM pg_locks l WHERE NOT l.granted) AS waiting_locks
    \\FROM pg_stat_database d,
    \\  (SELECT count(*) AS connections,
    \\          count(*) FILTER (WHERE state = 'active') AS active
    \\   FROM pg_stat_activity
    \\   WHERE datname = current_database() AND application_name <> 'ryven') a
    \\WHERE d.datname = current_database()
;

pub const Totals = struct {
    commits: i64,
    rollbacks: i64,
    blocks_read: i64,
    blocks_hit: i64,
    rows_read: i64,
    rows_inserted: i64,
    rows_updated: i64,
    rows_deleted: i64,
    deadlocks: i64,
    temp_bytes: i64,
    connections: i64,
    active: i64,
    waiting_locks: i64,
};

/// The rates between two readings, and the gauges at the second.
pub const Sample = struct {
    /// Filled in when sent: how long ago this was taken.
    seconds_ago: i64 = 0,
    commits_per_second: f64,
    rollbacks_per_second: f64,
    /// Of the blocks read in the interval, the share found in memory;
    /// null when none were read.
    cache_hit_ratio: ?f64,
    rows_read_per_second: f64,
    rows_inserted_per_second: f64,
    rows_updated_per_second: f64,
    rows_deleted_per_second: f64,
    deadlocks: i64,
    temp_bytes_per_second: f64,
    connections: i64,
    active: i64,
    waiting_locks: i64,

    /// Null when a total went down: the statistics were reset in between.
    pub fn between(before: Totals, after: Totals, seconds: f64) ?Sample {
        inline for (std.meta.fields(Totals)) |field| {
            if (comptime isGauge(field.name)) continue;
            if (@field(after, field.name) < @field(before, field.name)) return null;
        }
        const rate = struct {
            fn of(a: i64, b: i64, s: f64) f64 {
                return @as(f64, @floatFromInt(b - a)) / s;
            }
        }.of;
        const read = after.blocks_read - before.blocks_read;
        const hit = after.blocks_hit - before.blocks_hit;
        return .{
            .commits_per_second = rate(before.commits, after.commits, seconds),
            .rollbacks_per_second = rate(before.rollbacks, after.rollbacks, seconds),
            .cache_hit_ratio = if (read + hit == 0) null else @as(f64, @floatFromInt(hit)) / @as(f64, @floatFromInt(read + hit)),
            .rows_read_per_second = rate(before.rows_read, after.rows_read, seconds),
            .rows_inserted_per_second = rate(before.rows_inserted, after.rows_inserted, seconds),
            .rows_updated_per_second = rate(before.rows_updated, after.rows_updated, seconds),
            .rows_deleted_per_second = rate(before.rows_deleted, after.rows_deleted, seconds),
            .deadlocks = after.deadlocks - before.deadlocks,
            .temp_bytes_per_second = rate(before.temp_bytes, after.temp_bytes, seconds),
            .connections = after.connections,
            .active = after.active,
            .waiting_locks = after.waiting_locks,
        };
    }

    fn isGauge(comptime name: []const u8) bool {
        return std.mem.eql(u8, name, "connections") or
            std.mem.eql(u8, name, "active") or
            std.mem.eql(u8, name, "waiting_locks");
    }
};

/// The samples, oldest first once full.
pub const Ring = struct {
    samples: [capacity]Sample = undefined,
    /// When each was taken, on the monotonic clock.
    taken: [capacity]Io.Timestamp = undefined,
    len: usize = 0,
    /// Where the next goes.
    next: usize = 0,

    pub fn push(ring: *Ring, sample: Sample, at: Io.Timestamp) void {
        ring.samples[ring.next] = sample;
        ring.taken[ring.next] = at;
        ring.next = (ring.next + 1) % capacity;
        ring.len = @min(ring.len + 1, capacity);
    }

    /// The `i`th oldest.
    pub fn nth(ring: *const Ring, i: usize) struct { Sample, Io.Timestamp } {
        const index = (ring.next + capacity - ring.len + i) % capacity;
        return .{ ring.samples[index], ring.taken[index] };
    }

    pub fn writeJson(ring: *const Ring, writer: *Io.Writer, now: Io.Timestamp) !void {
        try writer.print("{{\"interval_seconds\":{d},\"samples\":[", .{interval_seconds});
        for (0..ring.len) |i| {
            var sample, const taken = ring.nth(i);
            sample.seconds_ago = @intCast(@divFloor(taken.durationTo(now).nanoseconds, std.time.ns_per_s));
            if (i > 0) try writer.writeByte(',');
            try std.json.Stringify.value(sample, .{}, writer);
        }
        try writer.writeAll("]}");
    }
};

pub const History = struct {
    io: Io,
    db: *pg.Pool,
    statement_timeout_ms: u32,
    mutex: Io.Mutex = .init,
    ring: Ring = .{},
    last: ?struct { totals: Totals, at: Io.Timestamp } = null,
    stop: Io.Event = .unset,
    thread: ?std.Thread = null,

    /// Takes the first reading now, then one every `interval_seconds`.
    pub fn start(history: *History) !void {
        history.thread = try std.Thread.spawn(.{}, loop, .{history});
    }

    pub fn deinit(history: *History) void {
        history.stop.set(history.io);
        if (history.thread) |thread| thread.join();
        history.thread = null;
    }

    fn loop(history: *History) void {
        while (true) {
            history.sample() catch |err| std.log.warn("history: could not read the statistics: {any}", .{err});
            history.stop.waitTimeout(history.io, .{ .duration = .{
                .raw = .fromSeconds(interval_seconds),
                .clock = .awake,
            } }) catch |err| switch (err) {
                error.Timeout => continue,
                error.Canceled => return,
            };
            return;
        }
    }

    /// Reads the totals, and keeps the rates since the last reading.
    pub fn sample(history: *History) !void {
        const totals = try history.read();
        const now = Io.Timestamp.now(history.io, .awake);
        defer history.last = .{ .totals = totals, .at = now };
        const last = history.last orelse return;
        const seconds = @as(f64, @floatFromInt(last.at.durationTo(now).nanoseconds)) / std.time.ns_per_s;
        if (seconds <= 0) return;
        const s = Sample.between(last.totals, totals, seconds) orelse return;
        history.mutex.lockUncancelable(history.io);
        defer history.mutex.unlock(history.io);
        history.ring.push(s, now);
    }

    fn read(history: *History) !Totals {
        const conn = try history.db.acquire();
        defer history.db.release(conn);
        try query.reset(conn, .{ .statement_timeout_ms = history.statement_timeout_ms });
        var row = (try conn.row(totals_sql, .{})) orelse return error.NoStatistics;
        defer row.deinit() catch {};
        var totals: Totals = undefined;
        inline for (std.meta.fields(Totals), 0..) |field, i| {
            @field(totals, field.name) = try row.get(i64, i);
        }
        return totals;
    }

    /// The samples as JSON, allocated from `allocator`.
    pub fn json(history: *History, allocator: std.mem.Allocator) ![]u8 {
        var out: Io.Writer.Allocating = .init(allocator);
        errdefer out.deinit();
        history.mutex.lockUncancelable(history.io);
        defer history.mutex.unlock(history.io);
        try history.ring.writeJson(&out.writer, Io.Timestamp.now(history.io, .awake));
        return out.toOwnedSlice();
    }
};

test "a sample is the rates between two readings" {
    const before: Totals = .{
        .commits = 100,
        .rollbacks = 4,
        .blocks_read = 10,
        .blocks_hit = 90,
        .rows_read = 1000,
        .rows_inserted = 0,
        .rows_updated = 0,
        .rows_deleted = 0,
        .deadlocks = 0,
        .temp_bytes = 0,
        .connections = 3,
        .active = 1,
        .waiting_locks = 0,
    };
    var after = before;
    after.commits = 150;
    after.blocks_read = 20;
    after.blocks_hit = 120;
    after.rows_read = 3000;
    after.connections = 5;
    const s = Sample.between(before, after, 10).?;
    try std.testing.expectEqual(5.0, s.commits_per_second);
    try std.testing.expectEqual(0.0, s.rollbacks_per_second);
    try std.testing.expectEqual(0.75, s.cache_hit_ratio.?);
    try std.testing.expectEqual(200.0, s.rows_read_per_second);
    try std.testing.expectEqual(5, s.connections);

    // Nothing read: no ratio, not 0%.
    try std.testing.expectEqual(null, Sample.between(before, before, 10).?.cache_hit_ratio);
    // A gauge may fall; a total falls only when the statistics were reset.
    after.connections = 1;
    try std.testing.expect(Sample.between(before, after, 10) != null);
    after.commits = 1;
    try std.testing.expectEqual(null, Sample.between(before, after, 10));
}

test "the ring keeps the last hour, the oldest first" {
    var ring: Ring = .{};
    const zero = std.mem.zeroes(Sample);
    for (0..capacity + 5) |i| {
        var s = zero;
        s.connections = @intCast(i);
        ring.push(s, .{ .nanoseconds = @intCast(i * interval_seconds * std.time.ns_per_s) });
    }
    try std.testing.expectEqual(capacity, ring.len);
    try std.testing.expectEqual(5, ring.nth(0)[0].connections);
    try std.testing.expectEqual(capacity + 4, ring.nth(capacity - 1)[0].connections);

    var buf: [1 << 17]u8 = undefined;
    var writer: Io.Writer = .fixed(&buf);
    const now: Io.Timestamp = .{ .nanoseconds = @intCast((capacity + 4) * interval_seconds * std.time.ns_per_s) };
    try ring.writeJson(&writer, now);
    const Parsed = struct { interval_seconds: i64, samples: []const Sample };
    const parsed = try std.json.parseFromSlice(Parsed, std.testing.allocator, writer.buffered(), .{});
    defer parsed.deinit();
    try std.testing.expectEqual(capacity, parsed.value.samples.len);
    try std.testing.expectEqual((capacity - 1) * interval_seconds, parsed.value.samples[0].seconds_ago);
    try std.testing.expectEqual(0, parsed.value.samples[capacity - 1].seconds_ago);
}
