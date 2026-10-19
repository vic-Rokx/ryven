const std = @import("std");
const Vapor = @import("vapor");
const ErrorStore = @import("ErrorStore.zig");
const Opaque = @import("opaque-ui");
const Router = @import("../ryven/Router.zig");
const Toast = Opaque.Toast;
const RequestStore = @import("../ryven/RequestStore.zig");

// ── Types ────────────────────────────────────────────────────────────

pub const ReplayStatus = enum {
    idle,
    replaying,
    completed,
    failed,
};

pub const DiffLine = struct {
    kind: DiffKind,
    original: []const u8,
    replayed: []const u8,
};

pub const DiffKind = enum {
    same,
    changed,
    added,
    removed,
};

pub const DiffResult = struct {
    status_changed: bool = false,
    original_status: u32 = 0,
    replayed_status: u32 = 0,
    body_diff: []const DiffLine = &.{},
    header_diff: []const DiffLine = &.{},
    original_elapsed: i64 = 0,
    replayed_elapsed: i64 = 0,
    is_fixed: bool = false,
};

// ── State ────────────────────────────────────────────────────────────

pub var status: ReplayStatus = .idle;
pub var replay_response: ?ErrorStore.ResponseSnapshot = null;
pub var diff_result: ?DiffResult = null;
pub var error_message: ?Vapor.Fetch.ErrorResponse = null;

var start_time: i64 = 0;
pub var current_error: ?*ErrorStore.ErrorEvent = null;
var allocator: std.mem.Allocator = undefined;

// ── Lifecycle ────────────────────────────────────────────────────────

pub fn init(alloc: std.mem.Allocator) void {
    allocator = alloc;
}

// ── Replay ──────────────────────────────────────────────────────────

const fetch = Vapor.fetch;

/// Replay the exact request that caused the error.
pub fn replayRequest(err: *ErrorStore.ErrorEvent) void {
    const req = err.request orelse return;
    if (req.url.len == 0) return;

    current_error = err;
    status = .replaying;
    error_message = null;
    replay_response = null;
    diff_result = null;
    start_time = Vapor.Kit.milliTimestamp();

    // Build URL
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

    // TODO: attach original headers including auth token
    fetch(url, .{
        .method = method,
        .body = if (req.body.len > 0) req.body else null,
    }).handle(handleReplayResponse, .{});
}

fn handleReplayResponse(resp: Vapor.Fetch.Result) void {
    const elapsed = Vapor.Kit.milliTimestamp() - start_time;

    switch (resp) {
        .ok => |ok_resp| {
            var header_list = Vapor.Array(ErrorStore.Header).init(allocator);
            if (ok_resp.headers) |headers| {
                var iter = headers.iterator();
                while (iter.next()) |field| {
                    header_list.append(.{
                        .key = Vapor.dupe(field.name, .persist),
                        .value = Vapor.dupe(field.value, .persist),
                    }) catch unreachable;
                }
            }

            const body = Vapor.dupe(ok_resp.body, .persist);

            replay_response = .{
                .status_code = ok_resp.status,
                .body = body,
                .headers = header_list.items,
                .elapsed_ms = elapsed,
            };

            status = .completed;
            computeDiff();
        },
        .err => |err_resp| {
            error_message = .{
                .code = err_resp.code,
                .message = Vapor.dupe(err_resp.message, .persist),
                .body = Vapor.dupe(err_resp.body, .persist),
                .url = Vapor.dupe(err_resp.url, .persist),
                .elapsed_ms = err_resp.elapsed_ms,
                .kind = err_resp.kind,
            };
            status = .failed;
            Toast.err(.{ .title = "Error", .description = Vapor.fmtln("{d} {s}", .{ err_resp.code, err_resp.message }) });
        },
    }
}

// ── Diff Engine ─────────────────────────────────────────────────────

fn computeDiff() void {
    const err = current_error orelse return;
    const original = err.response orelse return;
    const replayed = replay_response orelse return;

    // Status diff
    const status_changed = original.status_code != replayed.status_code;

    // Body diff — line-by-line comparison
    var body_diffs = Vapor.Array(DiffLine).init(allocator);
    const orig_lines = splitLines(original.body);
    const replay_lines = splitLines(replayed.body);

    const max_lines = @max(orig_lines.len, replay_lines.len);
    for (0..max_lines) |i| {
        const orig_line = if (i < orig_lines.len) orig_lines[i] else "";
        const replay_line = if (i < replay_lines.len) replay_lines[i] else "";

        if (i >= orig_lines.len) {
            body_diffs.append(.{ .kind = .added, .original = "", .replayed = replay_line }) catch unreachable;
        } else if (i >= replay_lines.len) {
            body_diffs.append(.{ .kind = .removed, .original = orig_line, .replayed = "" }) catch unreachable;
        } else if (std.mem.eql(u8, orig_line, replay_line)) {
            body_diffs.append(.{ .kind = .same, .original = orig_line, .replayed = replay_line }) catch unreachable;
        } else {
            body_diffs.append(.{ .kind = .changed, .original = orig_line, .replayed = replay_line }) catch unreachable;
        }
    }

    // Header diff
    var header_diffs = Vapor.Array(DiffLine).init(allocator);
    for (original.headers) |oh| {
        var found = false;
        for (replayed.headers) |rh| {
            if (std.mem.eql(u8, oh.key, rh.key)) {
                found = true;
                if (std.mem.eql(u8, oh.value, rh.value)) {
                    header_diffs.append(.{
                        .kind = .same,
                        .original = Vapor.fmtArena("{s}: {s}", .{ oh.key, oh.value }, .persist),
                        .replayed = Vapor.fmtArena("{s}: {s}", .{ rh.key, rh.value }, .persist),
                    }) catch unreachable;
                } else {
                    header_diffs.append(.{
                        .kind = .changed,
                        .original = Vapor.fmtArena("{s}: {s}", .{ oh.key, oh.value }, .persist),
                        .replayed = Vapor.fmtArena("{s}: {s}", .{ rh.key, rh.value }, .persist),
                    }) catch unreachable;
                }
                break;
            }
        }
        if (!found) {
            header_diffs.append(.{
                .kind = .removed,
                .original = Vapor.fmtArena("{s}: {s}", .{ oh.key, oh.value }, .persist),
                .replayed = "",
            }) catch unreachable;
        }
    }
    for (replayed.headers) |rh| {
        var found = false;
        for (original.headers) |oh| {
            if (std.mem.eql(u8, oh.key, rh.key)) {
                found = true;
                break;
            }
        }
        if (!found) {
            header_diffs.append(.{
                .kind = .added,
                .original = "",
                .replayed = Vapor.fmtArena("{s}: {s}", .{ rh.key, rh.value }, .persist),
            }) catch unreachable;
        }
    }

    // Determine if the issue is fixed
    const was_error = original.status_code >= 400;
    const now_ok = replayed.status_code >= 200 and replayed.status_code < 400;

    diff_result = .{
        .status_changed = status_changed,
        .original_status = original.status_code,
        .replayed_status = replayed.status_code,
        .body_diff = body_diffs.items,
        .header_diff = header_diffs.items,
        .original_elapsed = original.elapsed_ms,
        .replayed_elapsed = replayed.elapsed_ms,
        .is_fixed = was_error and now_ok,
    };
}

fn splitLines(text: []const u8) []const []const u8 {
    var lines = Vapor.Array([]const u8).init(allocator);
    var start: usize = 0;
    for (text, 0..) |c, i| {
        if (c == '\n') {
            lines.append(text[start..i]) catch unreachable;
            start = i + 1;
        }
    }
    if (start < text.len) {
        lines.append(text[start..]) catch unreachable;
    }
    if (lines.items.len == 0) {
        lines.append(text) catch unreachable;
    }
    return lines.items;
}

// ── Open in API Tester ──────────────────────────────────────────────

pub var serialized_error: ?SerRequest = null;

pub const SerRequest = struct {
    method: []const u8,
    url: []const u8,
    body: []const u8,
    headers: []const RequestStore.Header = &.{},
    error_id: []const u8,
    error_title: []const u8,
};

/// Navigates to the Router page with this error's request pre-loaded.
pub fn openInRouter(err: *ErrorStore.ErrorEvent) void {
    const req = err.request orelse return;

    // Store the request data for the Router to pick up
    const key = "ryven.error_to_router";

    var writer = std.Io.Writer.fixed(&serialize_buf);
    defer writer.flush() catch unreachable;
    serialized_error = SerRequest{
        .method = req.method.label(),
        .url = req.url,
        .body = req.body,
        .headers = req.headers,
        .error_id = err.id,
        .error_title = err.title,
    };

    std.json.Stringify.value(serialized_error.?, .{}, &writer) catch unreachable;

    Vapor.lib.store(key, writer.buffer[0..writer.end]);

    // Navigate to the Router
    Router.openErrorRequest(serialized_error);
    Vapor.navigate("/router");
}

var serialize_buf: [16384]u8 = undefined;

// ── Reset ───────────────────────────────────────────────────────────

pub fn reset() void {
    status = .idle;
    replay_response = null;
    diff_result = null;
    error_message = null;
    current_error = null;
}
