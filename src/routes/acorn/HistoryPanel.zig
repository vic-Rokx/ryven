const std = @import("std");
const Vapor = @import("vapor");

const Opaque = @import("opaque-ui");
const Icon = Vapor.Icon;
const Row = Vapor.Row;
const Stack = Vapor.Stack;
const Text = Vapor.Text;

const QueryStore = @import("QueryStore.zig");
const SQLEditor = @import("Sqleditorpage.zig");
const Theme = @import("Overview.zig").Theme;

// ── Constants ────────────────────────────────────────────────────────

const MAX_ENTRIES: usize = 50;
const STORAGE_KEY = "ryven.history";

// ── Types ────────────────────────────────────────────────────────────

pub const Status = enum {
    success,
    error_,

    pub fn label(self: Status) []const u8 {
        return switch (self) {
            .success => "OK",
            .error_ => "ERR",
        };
    }
};

pub const Entry = struct {
    sql: []const u8 = "",
    timestamp: i64 = 0,
    status: Status = .success,
    row_count: usize = 0,
    error_message: []const u8 = "",
};

const JsonHistory = struct {
    entries: []const SerializedEntry = &.{},
};

/// Simplified struct for JSON round-tripping (enums as strings).
const SerializedEntry = struct {
    sql: []const u8 = "",
    timestamp: i64 = 0,
    status: []const u8 = "success",
    row_count: usize = 0,
    error_message: []const u8 = "",
};

// ── State ────────────────────────────────────────────────────────────

var entries: Vapor.Array(Entry) = undefined;
var allocator: std.mem.Allocator = undefined;
var buffer: [8192]u8 = undefined;

// ── Lifecycle ────────────────────────────────────────────────────────

pub fn init(alloc: std.mem.Allocator) void {
    allocator = alloc;
    entries = Vapor.Array(Entry).init(alloc);
    loadFromStorage();
}

fn loadFromStorage() void {
    const json = Vapor.lib.getStore([]const u8, STORAGE_KEY) orelse return;

    const parsed: ?std.json.Parsed(JsonHistory) = std.json.parseFromSlice(
        JsonHistory,
        allocator,
        json,
        .{},
    ) catch |err| blk: {
        std.log.err("Failed to parse history: {any}", .{err});
        break :blk null;
    };

    if (parsed) |p| {
        defer p.deinit();
        for (p.value.entries) |se| {
            entries.append(.{
                .sql = allocator.dupe(u8, se.sql) catch unreachable,
                .timestamp = se.timestamp,
                .status = if (std.mem.eql(u8, se.status, "ERR")) .error_ else .success,
                .row_count = se.row_count,
                .error_message = allocator.dupe(u8, se.error_message) catch unreachable,
            }) catch unreachable;
        }
    }
}

// ── Public API (called by ResultStore) ───────────────────────────────

pub fn recordSuccess(sql: []const u8, row_count: usize) void {
    appendEntry(.{
        .sql = allocator.dupe(u8, sql) catch unreachable,
        .timestamp = Vapor.DateTime.now().toTimestamp(),
        .status = .success,
        .row_count = row_count,
        .error_message = "",
    });
}

pub fn recordError(sql: []const u8, message: []const u8) void {
    appendEntry(.{
        .sql = allocator.dupe(u8, sql) catch unreachable,
        .timestamp = Vapor.DateTime.now().toTimestamp(),
        .status = .error_,
        .row_count = 0,
        .error_message = allocator.dupe(u8, message) catch unreachable,
    });
}

fn appendEntry(entry: Entry) void {
    // Drop oldest if at capacity
    if (entries.items.len >= MAX_ENTRIES) {
        const removed = entries.orderedRemove(entries.items.len - 1);
        allocator.free(removed.sql);
        if (removed.error_message.len > 0) allocator.free(removed.error_message);
    }

    // Prepend (newest first)
    entries.insert(0, entry) catch unreachable;
    persist();
}

fn persist() void {
    // Build serialized slice on frame allocator
    const frame = Vapor.arena(.frame);
    var serialized = Vapor.Array(SerializedEntry).init(frame);
    for (entries.items) |e| {
        serialized.append(.{
            .sql = e.sql,
            .timestamp = e.timestamp,
            .status = e.status.label(),
            .row_count = e.row_count,
            .error_message = e.error_message,
        }) catch unreachable;
    }

    var writer = std.Io.Writer.fixed(&buffer);
    defer writer.flush() catch unreachable;
    std.json.Stringify.value(JsonHistory{ .entries = serialized.items }, .{}, &writer) catch unreachable;
    Vapor.lib.store(STORAGE_KEY, writer.buffer[0..writer.end]);
}

// ── Actions ──────────────────────────────────────────────────────────

fn deleteEntry(entry: *const Entry) void {
    // Find index by pointer offset
    const base = @intFromPtr(entries.items.ptr);
    const ptr = @intFromPtr(entry);
    const idx = (ptr - base) / @sizeOf(Entry);

    const removed = entries.orderedRemove(idx);
    if (removed.sql.len > 0) allocator.free(removed.sql);
    if (removed.error_message.len > 0) allocator.free(removed.error_message);
    persist();
}

fn loadEntry(entry: *const Entry) void {
    SQLEditor.editor.text = entry.sql;
    SQLEditor.editor.parse();
    @import("Sidebar.zig").phone_open = false;
}

fn saveAsQuery(entry: *const Entry) void {
    // Delegate to Sidebar's addTab flow, then overwrite the SQL
    const Sidebar = @import("Sidebar.zig");
    Sidebar.addTab();

    // The new query is the last one — update its SQL
    const idx = QueryStore.count() - 1;
    QueryStore.selectAndLoad(idx);
    QueryStore.updateCurrentSql(entry.sql);
    SQLEditor.editor.text = entry.sql;
    SQLEditor.editor.parse();
}

// ── Render Helpers ───────────────────────────────────────────────────

fn truncateSql(sql: []const u8) []const u8 {
    const max_len: usize = 60;
    if (sql.len <= max_len) return sql;
    return sql[0..max_len];
}

fn formatTimestamp(ts: i64) []const u8 {
    const dt = Vapor.DateTime.fromTimestamp(ts) catch return "unknown";
    return Vapor.fmtArena("{d:0>2}:{d:0>2}:{d:0>2}", .{ dt.hour, dt.minute, dt.second }, .frame);
}

// ── Render ───────────────────────────────────────────────────────────

pub fn render() void {
    if (entries.items.len == 0) {
        Row()
            .width(.expand)
            .padding(.xy(12, 16))
            .layout(.center)
            .children({
            Text("No queries executed yet.")
                .font(14, 300, .palette(.text_color))
                .end();
        });
        return;
    }

    Stack()
        .width(.expand)
        .height(.expand)
        .padding(.vertical(12))
        .spacing(4)
        .scroll(.scrollY())
        .children({
        for (entries.items) |*entry| {
            const is_error = entry.status == .error_;

            Row()
                .width(.expand)
                .border(.thin(if (is_error) .palette(.danger) else .palette(.border_color_light)))
                .padding(.xy(10, 8))
                .spacing(8)
                .wrap(.wrap)
                .children({

                // ── Top row: status badge + timestamp ──
                Row()
                    .width(.percent(100))
                    .layout(.x_between_center)
                    .children({
                    Row()
                        .layout(.left_center)
                        .spacing(6)
                        .children({
                        // Status dot
                        Row()
                            .size(.squarePx(8))
                            .background(if (is_error) .palette(.danger) else .palette(.success))
                            .radius(.all(4))
                            .children({});
                        Text(if (is_error) "Error" else Vapor.fmtArena("{d} rows", .{entry.row_count}, .frame))
                            .font(12, 300, .palette(.text_color))
                            .end();
                    });
                    Text(formatTimestamp(entry.timestamp))
                        .font(12, 300, .palette(.text_color))
                        .end();
                });

                // ── SQL preview ──
                Text(truncateSql(entry.sql))
                    .font(13, 300, .palette(.text_color))
                    .fontFamily("IBM Plex Mono,monospace")
                    .end();

                // ── Error message (if any) ──
                if (is_error and entry.error_message.len > 0) {
                    Text(entry.error_message)
                        .font(12, 300, .palette(.danger))
                        .end();
                }

                // ── Action buttons ──
                Row()
                    .width(.percent(100))
                    .layout(.right_center)
                    .spacing(4)
                    .children({
                    Vapor.Button(loadEntry, .{entry})
                        .padding(.xy(8, 4))
                        .pointer()
                        .textColor(.palette(.text_color))
                        .hover(.{ .background = .palette(.tint), .text_color = .palette(.background) })
                        .children({
                        Icon(.terminal)
                            .fontSize(12)
                            .end();
                        Text("Load")
                            .fontSize(12)
                            .fontFamily("IBM Plex Mono,monospace")
                            .end();
                    });
                    Vapor.Button(saveAsQuery, .{entry})
                        .padding(.xy(8, 4))
                        .pointer()
                        .textColor(.palette(.text_color))
                        .hover(.{ .background = .palette(.tint), .text_color = .palette(.background) })
                        .children({
                        Icon(.floppy)
                            .fontSize(12)
                            .end();
                        Text("Save")
                            .fontSize(12)
                            .fontFamily("IBM Plex Mono,monospace")
                            .end();
                    });
                    Vapor.Button(deleteEntry, .{entry})
                        .padding(.xy(8, 4))
                        .pointer()
                        .textColor(.palette(.text_color))
                        .hover(.{ .background = .palette(.danger), .text_color = .palette(.background) })
                        .children({
                        Icon(.trash)
                            .fontSize(12)
                            .end();
                        Text("Delete")
                            .fontSize(12)
                            .fontFamily("IBM Plex Mono,monospace")
                            .end();
                    });
                });
            });
        }
    });
}
