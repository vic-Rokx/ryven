//! The last week of the database's activity, for the overview's charts.
//!
//! Postgres keeps running totals (commits, rows read, blocks from disk)
//! and no history, so a thread reads them every `interval_seconds` and
//! keeps the rates between readings. The charts then start full when the
//! page opens, not empty.
//!
//! With a `path`, each sample is also a line of a file there, read back
//! at the next start, so the charts outlive a restart: about 7 MB for a
//! week, which is all that is kept. ryven writes it as the user running
//! it, in their own state directory (`main`), as any command-line tool
//! keeps its files; the browser never touches it.
//!
//! `GET /stats/history?range=hour|day|week` is `{"interval_seconds": 10,
//! "samples": [...]}`, the oldest first; each sample is a `Sample` with
//! `seconds_ago` set. A day or a week comes in at most `points` samples,
//! each the samples of `interval_seconds` together.
const std = @import("std");
const Io = std.Io;
const pg = @import("pg_orm").pg;
const query = @import("query.zig");

pub const interval_seconds = 10;
/// A week: what is kept, in memory and in the file.
pub const retention_seconds = 7 * 24 * 3600;
pub const capacity = retention_seconds / interval_seconds;
/// The most samples a range is sent in.
pub const points = 360;
/// How often the file is written whole, dropping what is past
/// `retention_seconds`: every six hours of samples.
const rewrite_every = 6 * 3600 / interval_seconds;

/// How far back the charts look.
pub const Range = enum {
    hour,
    day,
    week,

    pub fn seconds(range: Range) i64 {
        return switch (range) {
            .hour => 3600,
            .day => 24 * 3600,
            .week => retention_seconds,
        };
    }

    /// What one sample sent stands for: 10 s over an hour, 4 min over a
    /// day, 28 min over a week.
    pub fn bucketSeconds(range: Range) i64 {
        return @max(interval_seconds, @divTrunc(range.seconds(), points));
    }
};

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
        inline for (@typeInfo(Totals).@"struct".field_names) |field_name| {
            if (comptime isGauge(field_name)) continue;
            if (@field(after, field_name) < @field(before, field_name)) return null;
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

    /// A line of the file: when it was taken (Unix seconds), then the
    /// fields in order, `-` for no cache hit ratio.
    pub fn writeLine(sample: Sample, writer: *Io.Writer, taken: i64) !void {
        try writer.print("{d}", .{taken});
        inline for (@typeInfo(Sample).@"struct".field_names[1..]) |field_name| {
            const value = @field(sample, field_name);
            switch (@FieldType(Sample, field_name)) {
                f64 => try writer.print(" {d:.3}", .{value}),
                ?f64 => if (value) |v| try writer.print(" {d:.5}", .{v}) else try writer.writeAll(" -"),
                i64 => try writer.print(" {d}", .{value}),
                else => comptime unreachable,
            }
        }
        try writer.writeByte('\n');
    }

    /// A line as `writeLine` writes it, and when it was taken.
    pub fn parseLine(line: []const u8) !struct { Sample, i64 } {
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const taken = try std.fmt.parseInt(i64, words.next() orelse return error.InvalidLine, 10);
        var sample: Sample = undefined;
        sample.seconds_ago = 0;
        inline for (@typeInfo(Sample).@"struct".field_names[1..]) |field_name| {
            const word = words.next() orelse return error.InvalidLine;
            @field(sample, field_name) = switch (@FieldType(Sample, field_name)) {
                f64 => try std.fmt.parseFloat(f64, word),
                ?f64 => if (std.mem.eql(u8, word, "-")) null else try std.fmt.parseFloat(f64, word),
                i64 => try std.fmt.parseInt(i64, word, 10),
                else => comptime unreachable,
            };
        }
        if (words.next() != null) return error.InvalidLine;
        return .{ sample, taken };
    }
};

/// Samples merged into one: the rates and the cache hits averaged, the
/// gauges at their highest (a lock waited on for 10 s of the 28 min still
/// shows), the deadlocks added up.
const Merged = struct {
    sum: Sample = std.mem.zeroes(Sample),
    count: usize = 0,
    hit_sum: f64 = 0,
    hit_count: usize = 0,

    fn add(m: *Merged, s: Sample) void {
        inline for (@typeInfo(Sample).@"struct".field_names[1..]) |field_name| {
            const name = field_name;
            if (comptime std.mem.eql(u8, name, "cache_hit_ratio")) {
                if (s.cache_hit_ratio) |r| {
                    m.hit_sum += r;
                    m.hit_count += 1;
                }
            } else if (comptime Sample.isGauge(name)) {
                @field(m.sum, name) = @max(@field(m.sum, name), @field(s, name));
            } else {
                @field(m.sum, name) += @field(s, name);
            }
        }
        m.count += 1;
    }

    fn sample(m: Merged) Sample {
        var out = m.sum;
        const n: f64 = @floatFromInt(m.count);
        inline for (@typeInfo(Sample).@"struct".field_names[1..]) |field_name| {
            if (@FieldType(Sample, field_name) == f64) @field(out, field_name) /= n;
        }
        out.cache_hit_ratio = if (m.hit_count == 0) null else m.hit_sum / @as(f64, @floatFromInt(m.hit_count));
        return out;
    }
};

/// The samples, oldest first once full. Its memory is taken at the first
/// `push`: a week of samples is about 7 MB.
pub const Ring = struct {
    samples: []Sample = &.{},
    /// When each was taken, in Unix seconds.
    taken: []i64 = &.{},
    len: usize = 0,
    /// Where the next goes.
    next: usize = 0,

    pub fn deinit(ring: *Ring, allocator: std.mem.Allocator) void {
        allocator.free(ring.samples);
        allocator.free(ring.taken);
        ring.* = .{};
    }

    pub fn push(ring: *Ring, allocator: std.mem.Allocator, sample: Sample, at: i64) !void {
        if (ring.samples.len == 0) {
            ring.samples = try allocator.alloc(Sample, capacity);
            errdefer allocator.free(ring.samples);
            ring.taken = try allocator.alloc(i64, capacity);
        }
        ring.samples[ring.next] = sample;
        ring.taken[ring.next] = at;
        ring.next = (ring.next + 1) % capacity;
        ring.len = @min(ring.len + 1, capacity);
    }

    /// The `i`th oldest.
    pub fn nth(ring: *const Ring, i: usize) struct { Sample, i64 } {
        const index = (ring.next + capacity - ring.len + i) % capacity;
        return .{ ring.samples[index], ring.taken[index] };
    }

    /// When the newest was taken, or null when there is none.
    pub fn newest(ring: *const Ring) ?i64 {
        if (ring.len == 0) return null;
        return ring.nth(ring.len - 1)[1];
    }

    /// The samples of the last `range` before `now` (Unix seconds), each
    /// bucket of `range.bucketSeconds()` merged into one, dated by its
    /// newest. An hour's buckets are a sample each.
    pub fn writeJson(ring: *const Ring, writer: *Io.Writer, now: i64, range: Range) !void {
        const bucket = range.bucketSeconds();
        try writer.print("{{\"interval_seconds\":{d},\"samples\":[", .{bucket});
        var first = true;
        var merged: Merged = .{};
        var merged_bucket: i64 = 0;
        var merged_at: i64 = 0;
        for (0..ring.len) |i| {
            const sample, const taken = ring.nth(i);
            const ago = now - taken;
            if (ago < 0 or ago >= range.seconds()) continue;
            // Buckets counted back from now, so the newest is always whole.
            const at_bucket = @divFloor(ago, bucket);
            if (merged.count > 0 and at_bucket != merged_bucket) {
                try writeSample(writer, merged.sample(), now - merged_at, &first);
                merged = .{};
            }
            merged.add(sample);
            merged_bucket = at_bucket;
            merged_at = taken;
        }
        if (merged.count > 0) try writeSample(writer, merged.sample(), now - merged_at, &first);
        try writer.writeAll("]}");
    }

    fn writeSample(writer: *Io.Writer, sample: Sample, seconds_ago: i64, first: *bool) !void {
        var s = sample;
        s.seconds_ago = seconds_ago;
        if (!first.*) try writer.writeByte(',');
        first.* = false;
        try std.json.Stringify.value(s, .{}, writer);
    }
};

pub const History = struct {
    io: Io,
    db: *pg.Pool,
    statement_timeout_ms: u32,
    /// The ring's memory, and the file's while it is read or written.
    allocator: std.mem.Allocator,
    /// The file the samples are kept in between runs; null keeps them in
    /// memory alone.
    path: ?[]const u8 = null,
    mutex: Io.Mutex = .init,
    ring: Ring = .{},
    /// The last reading, on the monotonic clock, for the rate since.
    last: ?struct { totals: Totals, at: Io.Timestamp } = null,
    stop: Io.Event = .unset,
    thread: ?std.Thread = null,
    /// `path`, open to add samples to; null when there is none, or once
    /// writing it failed.
    file: ?Io.File = null,
    /// Samples added to the file since it was last written whole.
    appended: usize = 0,

    /// Reads the file's samples back, then takes a reading now and one
    /// every `interval_seconds`.
    pub fn start(history: *History) !void {
        history.restore();
        history.thread = try std.Thread.spawn(.{}, loop, .{history});
    }

    pub fn deinit(history: *History) void {
        history.stop.set(history.io);
        if (history.thread) |thread| thread.join();
        history.thread = null;
        if (history.file) |file| file.close(history.io);
        history.file = null;
        history.ring.deinit(history.allocator);
    }

    /// The samples of the last week from `path`, oldest first; a line that
    /// does not read, or is no newer than the one before (a second ryven
    /// writing the same file), is passed over. Then the file is written
    /// again with only those, and kept open to add to.
    pub fn restore(history: *History) void {
        const path = history.path orelse return;
        const io = history.io;
        const now = unixNow(io);
        if (Io.Dir.cwd().readFileAlloc(io, path, history.allocator, .limited(64 * 1024 * 1024))) |contents| {
            defer history.allocator.free(contents);
            var lines = std.mem.splitScalar(u8, contents, '\n');
            var newest: i64 = 0;
            while (lines.next()) |line| {
                if (line.len == 0 or line[0] == '#') continue;
                const s, const taken = Sample.parseLine(line) catch continue;
                if (taken <= newest or now - taken >= retention_seconds) continue;
                history.ring.push(history.allocator, s, taken) catch break;
                newest = taken;
            }
        } else |err| switch (err) {
            error.FileNotFound => {},
            else => std.log.warn("history: could not read {s}: {any}", .{ path, err }),
        }
        history.rewrite() catch |err| {
            std.log.warn("history: could not write {s}, so it is kept in memory alone: {any}", .{ path, err });
        };
    }

    /// Writes the file whole from the ring, through a renamed temporary
    /// file, and opens it to add to.
    fn rewrite(history: *History) !void {
        const path = history.path orelse return;
        const io = history.io;
        if (history.file) |file| file.close(io);
        history.file = null;
        var out: Io.Writer.Allocating = .init(history.allocator);
        defer out.deinit();
        {
            history.mutex.lockUncancelable(io);
            defer history.mutex.unlock(io);
            try out.writer.writeAll("# ryven's samples of a database, every 10 s: when (Unix seconds), then the rates and gauges of history.zig's Sample\n");
            for (0..history.ring.len) |i| {
                const s, const taken = history.ring.nth(i);
                try s.writeLine(&out.writer, taken);
            }
        }
        if (std.fs.path.dirname(path)) |dir| try Io.Dir.cwd().createDirPath(io, dir);
        var atomic = try Io.Dir.cwd().createFileAtomic(io, path, .{ .permissions = permissions, .replace = true });
        defer atomic.deinit(io);
        try atomic.file.writeStreamingAll(io, out.written());
        try atomic.replace(io);
        history.file = try Io.Dir.cwd().createFile(io, path, .{ .truncate = false, .permissions = permissions });
        history.appended = 0;
    }

    /// Adds a sample to the end of the file, and writes it whole now and
    /// then, so what is past a week goes.
    fn append(history: *History, s: Sample, taken: i64) void {
        const file = history.file orelse return;
        const io = history.io;
        var buf: [512]u8 = undefined;
        var line: Io.Writer = .fixed(&buf);
        s.writeLine(&line, taken) catch return;
        const end = file.length(io) catch |err| return history.stopWriting(err);
        file.writePositionalAll(io, line.buffered(), end) catch |err| return history.stopWriting(err);
        history.appended += 1;
        if (history.appended >= rewrite_every) history.rewrite() catch |err| history.stopWriting(err);
    }

    fn stopWriting(history: *History, err: anyerror) void {
        std.log.warn("history: could not write {s}, so it is kept in memory alone from now: {any}", .{ history.path.?, err });
        if (history.file) |file| file.close(history.io);
        history.file = null;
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
        try history.record(s, unixNow(history.io));
    }

    /// Keeps `s`, taken at `taken` (Unix seconds), and adds it to the file.
    pub fn record(history: *History, s: Sample, taken: i64) !void {
        {
            history.mutex.lockUncancelable(history.io);
            defer history.mutex.unlock(history.io);
            // The clock went back (it was set): what is newer goes.
            while (history.ring.newest()) |newest| {
                if (newest < taken) break;
                history.ring.len -= 1;
                history.ring.next = (history.ring.next + capacity - 1) % capacity;
            }
            try history.ring.push(history.allocator, s, taken);
        }
        history.append(s, taken);
    }

    fn read(history: *History) !Totals {
        const conn = try history.db.acquire();
        defer history.db.release(conn);
        try query.reset(conn, .{ .statement_timeout_ms = history.statement_timeout_ms });
        var row = (try conn.row(totals_sql, .{})) orelse return error.NoStatistics;
        defer row.deinit() catch {};
        var totals: Totals = undefined;
        inline for (@typeInfo(Totals).@"struct".field_names, 0..) |field_name, i| {
            @field(totals, field_name) = try row.get(i64, i);
        }
        return totals;
    }

    /// The samples of `range` as JSON, allocated from `allocator`.
    pub fn json(history: *History, allocator: std.mem.Allocator, range: Range) ![]u8 {
        var out: Io.Writer.Allocating = .init(allocator);
        errdefer out.deinit();
        history.mutex.lockUncancelable(history.io);
        defer history.mutex.unlock(history.io);
        try history.ring.writeJson(&out.writer, unixNow(history.io), range);
        return out.toOwnedSlice();
    }
};

/// The file is the user's alone, as the config file is.
const permissions: Io.File.Permissions = if (@hasDecl(Io.File.Permissions, "fromMode")) .fromMode(0o600) else .default_file;

fn unixNow(io: Io) i64 {
    return @intCast(@divFloor(Io.Timestamp.now(io, .real).nanoseconds, std.time.ns_per_s));
}

/// Where a database's samples go in `dir`: its URL without the password
/// (`app.connectionLabel`) as a file name, `postgres@db.example_5432_shop`,
/// so the same database has the same file under any name it is kept by.
pub fn fileFor(allocator: std.mem.Allocator, dir: []const u8, label: []const u8) ![]const u8 {
    var name = label;
    if (std.mem.indexOf(u8, name, "://")) |i| name = name[i + 3 ..];
    const safe = try allocator.alloc(u8, name.len);
    defer allocator.free(safe);
    for (name, safe) |c, *out| out.* = if (std.ascii.isAlphanumeric(c) or c == '.' or c == '-' or c == '@') c else '_';
    return std.fmt.allocPrint(allocator, "{s}{c}{s}.history", .{ dir, std.fs.path.sep, if (safe.len > 0) safe else "database" });
}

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

test "the ring keeps the last week, the oldest first" {
    var ring: Ring = .{};
    defer ring.deinit(std.testing.allocator);
    const zero = std.mem.zeroes(Sample);
    for (0..capacity + 5) |i| {
        var s = zero;
        s.connections = @intCast(i);
        try ring.push(std.testing.allocator, s, @intCast(i * interval_seconds));
    }
    try std.testing.expectEqual(capacity, ring.len);
    try std.testing.expectEqual(5, ring.nth(0)[0].connections);
    try std.testing.expectEqual(capacity + 4, ring.nth(capacity - 1)[0].connections);
}

const Parsed = struct { interval_seconds: i64, samples: []const Sample };

fn sent(ring: *const Ring, now: i64, range: Range) !std.json.Parsed(Parsed) {
    var out: Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try ring.writeJson(&out.writer, now, range);
    return std.json.parseFromSlice(Parsed, std.testing.allocator, out.written(), .{});
}

test "an hour is sent a sample at a time, a day and a week in buckets" {
    var ring: Ring = .{};
    defer ring.deinit(std.testing.allocator);
    // Two days of samples, one every 10 s; `now` is the newest's time.
    const n = 2 * 24 * 3600 / interval_seconds;
    for (0..n) |i| {
        var s = std.mem.zeroes(Sample);
        s.commits_per_second = @floatFromInt(i % 2);
        s.waiting_locks = if (i == n - 7) 3 else 0;
        s.deadlocks = 1;
        s.cache_hit_ratio = if (i % 2 == 0) 0.5 else null;
        try ring.push(std.testing.allocator, s, @intCast(i * interval_seconds));
    }
    const now: i64 = (n - 1) * interval_seconds;

    const hour = try sent(&ring, now, .hour);
    defer hour.deinit();
    try std.testing.expectEqual(10, hour.value.interval_seconds);
    try std.testing.expectEqual(360, hour.value.samples.len);
    try std.testing.expectEqual(3590, hour.value.samples[0].seconds_ago);
    try std.testing.expectEqual(0, hour.value.samples[359].seconds_ago);

    const day = try sent(&ring, now, .day);
    defer day.deinit();
    try std.testing.expectEqual(240, day.value.interval_seconds);
    try std.testing.expectEqual(points, day.value.samples.len);
    const last = day.value.samples[points - 1];
    try std.testing.expectEqual(0, last.seconds_ago);
    // 24 samples merged: the rates averaged, the gauges at their highest,
    // the deadlocks added, the ratio over the samples that have one.
    try std.testing.expectEqual(0.5, last.commits_per_second);
    try std.testing.expectEqual(3, last.waiting_locks);
    try std.testing.expectEqual(24, last.deadlocks);
    try std.testing.expectEqual(0.5, last.cache_hit_ratio.?);

    // A week holds what there is: two days.
    const week = try sent(&ring, now, .week);
    defer week.deinit();
    try std.testing.expectEqual(1680, week.value.interval_seconds);
    try std.testing.expect(week.value.samples.len <= points);
    try std.testing.expect(week.value.samples[0].seconds_ago >= 2 * 24 * 3600 - 1680);
}

test "a sample is a line of the file, and reads back as it was" {
    var s = std.mem.zeroes(Sample);
    s.commits_per_second = 12.25;
    s.cache_hit_ratio = 0.99125;
    s.connections = 7;
    s.temp_bytes_per_second = 1048576;
    var buf: [512]u8 = undefined;
    var writer: Io.Writer = .fixed(&buf);
    try s.writeLine(&writer, 1_800_000_000);
    try std.testing.expectEqualStrings("1800000000 12.250 0.000 0.99125 0.000 0.000 0.000 0.000 0 1048576.000 7 0 0\n", writer.buffered());
    const back, const taken = try Sample.parseLine(std.mem.trimEnd(u8, writer.buffered(), "\n"));
    try std.testing.expectEqual(1_800_000_000, taken);
    try std.testing.expect(std.meta.eql(s, back));

    s.cache_hit_ratio = null;
    writer = .fixed(&buf);
    try s.writeLine(&writer, 1);
    try std.testing.expectEqual(null, (try Sample.parseLine(std.mem.trimEnd(u8, writer.buffered(), "\n")))[0].cache_hit_ratio);
    try std.testing.expectError(error.InvalidLine, Sample.parseLine("1 2 3"));
}

test "the file keeps the samples between runs, and only the last week of them" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}/history/db.history", .{tmp.sub_path});
    defer std.testing.allocator.free(path);
    const now = unixNow(io);

    var first: History = .{ .io = io, .db = undefined, .statement_timeout_ms = 0, .allocator = std.testing.allocator, .path = path };
    first.restore();
    var s = std.mem.zeroes(Sample);
    s.connections = 1;
    try first.record(s, now - retention_seconds - 60);
    s.connections = 2;
    try first.record(s, now - 120);
    s.connections = 3;
    try first.record(s, now - 60);
    first.deinit();

    // A line that does not read, and one no newer than the one before it
    // (another ryven writing the same file).
    {
        const file = try Io.Dir.cwd().createFile(io, path, .{ .truncate = false });
        defer file.close(io);
        var buf: [128]u8 = undefined;
        const lines = try std.fmt.bufPrint(&buf, "not a sample\n{d} 0 0 - 0 0 0 0 0 0 9 0 0\n", .{now - 90});
        try file.writePositionalAll(io, lines, try file.length(io));
    }

    var second: History = .{ .io = io, .db = undefined, .statement_timeout_ms = 0, .allocator = std.testing.allocator, .path = path };
    defer second.deinit();
    second.restore();
    try std.testing.expectEqual(2, second.ring.len);
    try std.testing.expectEqual(2, second.ring.nth(0)[0].connections);
    try std.testing.expectEqual(3, second.ring.nth(1)[0].connections);
    try std.testing.expectEqual(now - 60, second.ring.nth(1)[1]);

    // Written again with only those, readable by its owner alone.
    const contents = try Io.Dir.cwd().readFileAlloc(io, path, std.testing.allocator, .limited(1 << 20));
    defer std.testing.allocator.free(contents);
    try std.testing.expectEqual(3, std.mem.count(u8, contents, "\n"));
    const stat = try Io.Dir.cwd().statFile(io, path, .{});
    if (@hasDecl(@TypeOf(stat.permissions), "toMode")) try std.testing.expectEqual(0o600, stat.permissions.toMode() & 0o777);
}

test "a database's file is named by its URL without the password" {
    const path = try fileFor(std.testing.allocator, "/state", "postgres://alice@db.example:5433/shop");
    defer std.testing.allocator.free(path);
    try std.testing.expectEqualStrings("/state" ++ std.fs.path.sep_str ++ "alice@db.example_5433_shop.history", path);
}
