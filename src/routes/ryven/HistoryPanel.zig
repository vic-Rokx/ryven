const std = @import("std");
const Vapor = @import("vapor");
const RequestStore = @import("RequestStore.zig");

const Opaque = @import("../../components/Opaque.zig");
const Icon = Vapor.Icon;
const Box = Vapor.Box;
const Stack = Vapor.Stack;
const Text = Vapor.Text;

// ── Constants ────────────────────────────────────────────────────────

const MAX_ENTRIES: usize = 50;
const STORAGE_KEY = "ryven.router_history";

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
    method: []const u8 = "",
    url: []const u8 = "",
    timestamp: i64 = 0,
    status: Status = .success,
    status_code: u32 = 0,
    elapsed_ms: i64 = 0,
    error_message: []const u8 = "",
};

const JsonHistory = struct {
    entries: []const SerializedEntry = &.{},
};

const SerializedEntry = struct {
    method: []const u8 = "",
    url: []const u8 = "",
    timestamp: i64 = 0,
    status: []const u8 = "success",
    status_code: u32 = 0,
    elapsed_ms: i64 = 0,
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
        std.log.err("Failed to parse router history: {any}", .{err});
        break :blk null;
    };

    if (parsed) |p| {
        defer p.deinit();
        for (p.value.entries) |se| {
            entries.append(.{
                .method = allocator.dupe(u8, se.method) catch unreachable,
                .url = allocator.dupe(u8, se.url) catch unreachable,
                .timestamp = se.timestamp,
                .status = if (std.mem.eql(u8, se.status, "ERR")) .error_ else .success,
                .status_code = se.status_code,
                .elapsed_ms = se.elapsed_ms,
                .error_message = allocator.dupe(u8, se.error_message) catch unreachable,
            }) catch unreachable;
        }
    }
}

// ── Public API ───────────────────────────────────────────────────────

pub fn recordSuccess(method: []const u8, url: []const u8, status_code: u32, elapsed_ms: i64) void {
    appendEntry(.{
        .method = allocator.dupe(u8, method) catch unreachable,
        .url = allocator.dupe(u8, url) catch unreachable,
        .timestamp = Vapor.DateTime.now().toTimestamp(),
        .status = .success,
        .status_code = status_code,
        .elapsed_ms = elapsed_ms,
        .error_message = "",
    });
}

pub fn recordError(method: []const u8, url: []const u8, message: []const u8, elapsed_ms: i64) void {
    appendEntry(.{
        .method = allocator.dupe(u8, method) catch unreachable,
        .url = allocator.dupe(u8, url) catch unreachable,
        .timestamp = Vapor.DateTime.now().toTimestamp(),
        .status = .error_,
        .status_code = 0,
        .elapsed_ms = elapsed_ms,
        .error_message = allocator.dupe(u8, message) catch unreachable,
    });
}

fn appendEntry(entry: Entry) void {
    if (entries.items.len >= MAX_ENTRIES) {
        const removed = entries.orderedRemove(entries.items.len - 1);
        allocator.free(removed.method);
        allocator.free(removed.url);
        if (removed.error_message.len > 0) allocator.free(removed.error_message);
    }
    entries.insert(0, entry) catch unreachable;
    persist();
}

fn persist() void {
    const frame = Vapor.arena(.frame);
    var serialized = Vapor.Array(SerializedEntry).init(frame);
    for (entries.items) |e| {
        serialized.append(.{
            .method = e.method,
            .url = e.url,
            .timestamp = e.timestamp,
            .status = e.status.label(),
            .status_code = e.status_code,
            .elapsed_ms = e.elapsed_ms,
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
    const base = @intFromPtr(entries.items.ptr);
    const ptr = @intFromPtr(entry);
    const idx = (ptr - base) / @sizeOf(Entry);

    const removed = entries.orderedRemove(idx);
    if (removed.method.len > 0) allocator.free(removed.method);
    if (removed.url.len > 0) allocator.free(removed.url);
    if (removed.error_message.len > 0) allocator.free(removed.error_message);
    persist();
}

fn loadAsRequest(entry: *const Entry) void {
    const title = RequestStore.addRequest();
    _ = title;
    const idx = RequestStore.count() - 1;
    RequestStore.updateUrl(idx, entry.url);
    // Try to match the method
    const method: RequestStore.Method = if (std.mem.eql(u8, entry.method, "POST"))
        .POST
    else if (std.mem.eql(u8, entry.method, "PUT"))
        .PUT
    else if (std.mem.eql(u8, entry.method, "DELETE"))
        .DELETE
    else
        .GET;
    RequestStore.updateMethod(idx, method);
    RequestStore.selectAndLoad(idx);
}

// ── Render Helpers ───────────────────────────────────────────────────

fn truncateUrl(url: []const u8) []const u8 {
    const max_len: usize = 40;
    if (url.len <= max_len) return url;
    return url[0..max_len];
}

fn formatTimestamp(ts: i64) []const u8 {
    const dt = Vapor.DateTime.fromTimestamp(ts) catch return "unknown";
    return Vapor.fmtArena("{d:0>2}:{d:0>2}:{d:0>2}", .{ dt.hour, dt.minute, dt.second }, .frame);
}

fn methodColor(method: []const u8) Vapor.Types.Color {
    if (std.mem.eql(u8, method, "GET")) return .hex("#10b981");
    if (std.mem.eql(u8, method, "POST")) return .hex("#3b82f6");
    if (std.mem.eql(u8, method, "PUT")) return .hex("#f59e0b");
    if (std.mem.eql(u8, method, "DELETE")) return .hex("#ef4444");
    return .palette(.text_color);
}

// ── Render ───────────────────────────────────────────────────────────

pub fn render() void {
    if (entries.items.len == 0) {
        Box()
            .width(.expand)
            .padding(.xy(12, 16))
            .layout(.center)
            .children({
            Text("No requests sent yet.")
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
        .scroll(.scroll_y())
        .children({
        for (entries.items) |*entry| {
            const is_error = entry.status == .error_;

            Box()
                .width(.expand)
                .border(.simple(if (is_error) .hex("#ef4444") else .palette(.border_color_light)))
                .padding(.xy(10, 8))
                .spacing(6)
                .wrap(.wrap)
                .children({

                // Top row: method badge + status + timestamp
                Box()
                    .width(.percent(100))
                    .layout(.x_between_center)
                    .children({
                    Box()
                        .layout(.left_center)
                        .spacing(6)
                        .children({
                        // Method badge
                        Box()
                            .padding(.xy(6, 2))
                            .background(.{ .color = methodColor(entry.method) })
                            .radius(.all(2))
                            .children({
                            Text(entry.method)
                                .font(10, 600, .hex("#ffffff"))
                                .fontFamily("IBM Plex Mono,monospace")
                                .end();
                        });
                        if (!is_error) {
                            Vapor.TextFmt("{d}", .{entry.status_code})
                                .font(12, 300, if (entry.status_code >= 400) .hex("#ef4444") else .hex("#10b981"))
                                .end();
                        }
                        Vapor.TextFmt("{d}ms", .{entry.elapsed_ms})
                            .font(11, 300, .palette(.text_color))
                            .end();
                    });
                    Text(formatTimestamp(entry.timestamp))
                        .font(11, 300, .palette(.text_color))
                        .end();
                });

                // URL preview
                Text(truncateUrl(entry.url))
                    .font(12, 300, .palette(.text_color))
                    .fontFamily("IBM Plex Mono,monospace")
                    .end();

                // Error message
                if (is_error and entry.error_message.len > 0) {
                    Text(entry.error_message)
                        .font(11, 300, .hex("#ef4444"))
                        .end();
                }

                // Action buttons
                Box()
                    .width(.percent(100))
                    .layout(.right_center)
                    .spacing(4)
                    .children({
                    Vapor.ButtonCtx(loadAsRequest, .{entry})
                        .padding(.xy(6, 3))
                        .pointer()
                        .textColor(.palette(.text_color))
                        .hover(.{ .background = .palette(.tint), .text_color = .palette(.background) })
                        .children({
                        Icon(.plus)
                            .fontSize(11)
                            .end();
                        Text("New")
                            .fontSize(11)
                            .fontFamily("IBM Plex Mono,monospace")
                            .end();
                    });
                    Vapor.ButtonCtx(deleteEntry, .{entry})
                        .padding(.xy(6, 3))
                        .pointer()
                        .textColor(.palette(.text_color))
                        .hover(.{ .background = .hex("#ef4444"), .text_color = .palette(.background) })
                        .children({
                        Icon(.trash)
                            .fontSize(11)
                            .end();
                    });
                });
            });
        }
    });
}
