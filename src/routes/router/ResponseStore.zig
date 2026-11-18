const std = @import("std");
const Vapor = @import("vapor");
const RequestStore = @import("RequestStore.zig");
const HistoryPanel = @import("HistoryPanel.zig");

// ── Types ────────────────────────────────────────────────────────────

pub const ResponseHeader = struct {
    key: []const u8,
    value: []const u8,
};

pub const ResponseData = struct {
    status_code: u32 = 0,
    status_text: []const u8 = "",
    body: []const u8 = "",
    headers: []ResponseHeader = &.{},
    elapsed_ms: i64 = 0,
    size_bytes: usize = 0,
};

// ── State ────────────────────────────────────────────────────────────

pub var requesting: bool = false;
pub var response: ?ResponseData = null;
pub var error_message: ?Vapor.Fetch.ErrorResponse = null;

var start_time: i64 = 0;
var allocator: std.mem.Allocator = undefined;

// ── Lifecycle ────────────────────────────────────────────────────────

pub fn init(alloc: std.mem.Allocator) void {
    allocator = alloc;
}

// ── Submit ───────────────────────────────────────────────────────────

const fetch = Vapor.Fetch.Request.fetch;

/// Sends the current request: its method, URL, the headers turned on, and
/// its body unless the method takes none (a browser refuses a GET with a
/// body). A URL without a scheme is the backend's (`localhost:8080`).
pub fn submitRequest() void {
    const req = RequestStore.currentRequestPtr();
    if (req.url.len == 0) return;

    error_message = null;
    response = null;
    requesting = true;
    start_time = Vapor.Kit.milliTimestamp();

    const url = if (std.mem.startsWith(u8, req.url, "http"))
        Vapor.fmtln("{s}", .{req.url})
    else
        Vapor.fmtln("http://localhost:8080{s}", .{req.url});

    const method: Vapor.Fetch.Method = switch (req.method) {
        .GET => .GET,
        .POST => .POST,
        .PUT => .PUT,
        .DELETE => .DELETE,
        .PATCH => .PATCH,
    };

    var headers: std.ArrayList(Vapor.Fetch.Header) = .empty;
    const arena = Vapor.arena(.frame);
    for (req.headers()) |h| {
        const key = std.mem.trim(u8, h.key, " \t");
        if (!h.enabled or key.len == 0) continue;
        headers.append(arena, .{ .name = key, .value = h.value }) catch {};
    }

    const body_text = RequestStore.currentBodyEditor().text;
    const takes_body = req.method != .GET;

    fetch(url, .{
        .method = method,
        .extra_headers = headers.items,
        .body = if (takes_body and body_text.len > 0) body_text else null,
    }).handle(handleResponse, .{});
}

fn handleResponse(resp: Vapor.Fetch.Result) void {
    const elapsed = Vapor.Kit.milliTimestamp() - start_time;
    requesting = false;

    switch (resp) {
        .ok => |ok_resp| handleSuccess(ok_resp, elapsed),
        .err => |err_resp| handleError(err_resp, elapsed),
    }
}

fn handleSuccess(resp: Vapor.Fetch.Response, elapsed: i64) void {
    var header_list = Vapor.Array(ResponseHeader).init(allocator);
    // A response may come without headers the page can read.
    if (resp.headers) |hdrs| {
        var iter = hdrs.iterator();
        while (iter.next()) |entry| {
            header_list.append(.{
                .key = Vapor.dupe(entry.name, .persist),
                .value = Vapor.dupe(entry.value, .persist),
            }) catch unreachable;
        }
    }

    const body = Vapor.dupe(resp.body, .persist);
    response = .{
        .status_code = resp.status,
        .body = body,
        .headers = header_list.items,
        .elapsed_ms = elapsed,
        .size_bytes = body.len,
    };

    const req = RequestStore.currentRequest();
    HistoryPanel.recordSuccess(req.method.label(), req.url, response.?.status_code, elapsed);
}

/// An answer with an error status (4xx, 5xx) is a response like any other,
/// with its status and body. No answer at all (the server is down, or
/// CORS refused it) is the error message.
fn handleError(resp: Vapor.Fetch.ErrorResponse, elapsed: i64) void {
    const req = RequestStore.currentRequest();
    if (resp.kind == .http) {
        const body = Vapor.dupe(resp.body, .persist);
        response = .{
            .status_code = resp.code,
            .body = body,
            .elapsed_ms = elapsed,
            .size_bytes = body.len,
        };
        HistoryPanel.recordSuccess(req.method.label(), req.url, resp.code, elapsed);
        return;
    }
    error_message = resp;
    HistoryPanel.recordError(req.method.label(), req.url, resp.message, elapsed);
}

// ── Helpers ──────────────────────────────────────────────────────────

pub fn statusColor() Vapor.Types.Color {
    if (response) |r| {
        if (r.status_code >= 200 and r.status_code < 300) return .palette(.text_color);
        if (r.status_code >= 300 and r.status_code < 400) return .palette(.tint);
        if (r.status_code >= 400 and r.status_code < 500) return .palette(.danger);
        if (r.status_code >= 500) return .palette(.danger);
    }
    return .palette(.text_color);
}

pub fn formatSize() []const u8 {
    if (response) |r| {
        if (r.size_bytes < 1024) {
            return Vapor.fmtArena("{d} B", .{r.size_bytes}, .frame);
        } else if (r.size_bytes < 1024 * 1024) {
            const kb = @as(f32, @floatFromInt(r.size_bytes)) / 1024.0;
            return Vapor.fmtArena("{d:.1} KB", .{kb}, .frame);
        } else {
            const mb = @as(f32, @floatFromInt(r.size_bytes)) / (1024.0 * 1024.0);
            return Vapor.fmtArena("{d:.1} MB", .{mb}, .frame);
        }
    }
    return "0 B";
}

pub fn formatTiming() []const u8 {
    if (response) |r| {
        if (r.elapsed_ms < 1000) {
            return Vapor.fmtArena("{d} ms", .{r.elapsed_ms}, .frame);
        } else {
            const secs = @as(f32, @floatFromInt(r.elapsed_ms)) / 1000.0;
            return Vapor.fmtArena("{d:.2} s", .{secs}, .frame);
        }
    }
    return "0 ms";
}
