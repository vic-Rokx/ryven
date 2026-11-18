///! ErrorStore.zig — Full frontend data store for error tracking
///!
///! Fetches grouped errors, stack frames (→ StackTrace tree), trace events
///! (breadcrumbs), time-series data (chart), and handles status mutations + deletes.
const std = @import("std");
const Vapor = @import("vapor");
const backend = @import("../backend.zig");
const ErrorDetailPanel = @import("ErrorDetailPanel.zig");

const Opaque = @import("opaque-ui");
const StackTrace = Opaque.StackTrace;
const StackNode = Opaque.StackNode;
const Chart = Opaque.Chart;

// ============================================================================
// Types
// ============================================================================

pub const Status = enum {
    unresolved,
    resolved,
    ignored,
    regressed,

    pub fn label(self: Status) []const u8 {
        return switch (self) {
            .unresolved => "UNRESOLVED",
            .resolved => "RESOLVED",
            .ignored => "IGNORED",
            .regressed => "REGRESSED",
        };
    }

    pub fn color(self: Status) Vapor.Types.Color {
        return switch (self) {
            .unresolved => .palette(.danger),
            .resolved => .palette(.success),
            .ignored => .palette(.text_muted),
            .regressed => .palette(.danger),
        };
    }
};

pub const Severity = enum {
    fatal,
    error_,
    warning,
    info,

    pub fn label(self: Severity) []const u8 {
        return switch (self) {
            .fatal => "FATAL",
            .error_ => "ERROR",
            .warning => "WARN",
            .info => "INFO",
        };
    }

    pub fn color(self: Severity) Vapor.Types.Color {
        return switch (self) {
            .fatal => .palette(.danger),
            .error_ => .palette(.danger),
            .warning => .palette(.text_color),
            .info => .palette(.text_muted),
        };
    }
};

const RequestStore = @import("../router/RequestStore.zig");
/// A reported request's method and headers, as the API tester has them, so
/// a request opens there as it was.
pub const Method = RequestStore.Method;
pub const Header = RequestStore.Header;

pub const StackFrame = struct {
    file: []const u8 = "",
    function: []const u8 = "",
    line: u32 = 0,
    column: u32 = 0,
    context_lines: []const []const u8 = &.{},
    is_app_code: bool = true,
    frame_type: []const u8 = "unknown",
    wasm_function_index: ?i32 = null,
    wasm_offset: []const u8 = "",
};

pub const RequestSnapshot = struct {
    method: Method = .GET,
    url: []const u8 = "",
    headers: []const Header = &.{},
    body: []const u8 = "",
    status_code: ?u32 = null,
    elapsed_ms: ?i64 = null,
};

pub const ResponseSnapshot = struct {
    status_code: u32 = 0,
    body: []const u8 = "",
    headers: []const Header = &.{},
    elapsed_ms: i64 = 0,
};

pub const TraceEvent = struct {
    event_type: []const u8 = "",
    element_id: []const u8 = "",
    serialized_args: []const []const u8 = &.{"{}"},
    timestamp: i64 = 0,
    delta_ms: i32 = 0,
};

pub const ErrorEvent = struct {
    id: []const u8 = "",
    fingerprint: []const u8 = "",
    title: []const u8 = "",
    message: []const u8 = "",
    severity: Severity = .error_,
    status: Status = .unresolved,
    timestamp: i64 = 0,
    occurrence_count: u32 = 1,
    first_seen: i64 = 0,
    last_seen: i64 = 0,

    crash_function: []const u8 = "",
    crash_file: []const u8 = "",
    crash_line: u32 = 0,
    is_wasm_trap: bool = false,

    // Loaded on-demand
    stack_frames: []const StackFrame = &.{},
    trace_events: []const TraceEvent = &.{},
    frames_loaded: bool = false,
    events_loaded: bool = false,
    request_loaded: bool = false,

    // Request context (the fetch call that triggered the error)
    request: ?RequestSnapshot = null,
    response: ?ResponseSnapshot = null,

    // Context from the error report
    route: []const u8 = "",
    url: []const u8 = "",
    environment: []const u8 = "",
    release: []const u8 = "",
    user_id: []const u8 = "",
    user_agent: []const u8 = "",
    session_id: []const u8 = "",

    // Legacy compat
    handler: []const u8 = "",
    middleware: []const u8 = "",
    tags: []const []const u8 = &.{},
    resolved: bool = false,
    ignored: bool = false,
    assigned_to: []const u8 = "",
};

// ============================================================================
// JSON deserialization shapes
// ============================================================================

const JsonErrorGroup = struct {
    id: []const u8 = "",
    fingerprint: []const u8 = "",
    error_type: []const u8 = "",
    message: []const u8 = "",
    crash_function: ?[]const u8 = null,
    crash_file: ?[]const u8 = null,
    crash_line: ?i32 = null,
    is_wasm_trap: bool = false,
    occurrence_count: i64 = 1,
    first_seen: []const u8 = "0",
    last_seen: []const u8 = "0",
    status: []const u8 = "unresolved",
    // New context fields (denormalized on error_groups)
    environment: ?[]const u8 = null,
    release: ?[]const u8 = null,
    route: ?[]const u8 = null,
};

const JsonStackFrame = struct {
    position: i32 = 0,
    function_name: ?[]const u8 = null,
    file: ?[]const u8 = null,
    line: ?i32 = null,
    col: ?i32 = null,
    wasm_function_index: ?i32 = null,
    wasm_offset: ?[]const u8 = null,
    frame_type: []const u8 = "unknown",
};

const JsonTraceEvent = struct {
    event_type: []const u8 = "",
    element_id: ?[]const u8 = null,
    serialized_args: ?[]const []const u8 = null,
    timestamp: ?[]const u8 = null,
    delta_ms: ?i32 = null,
};

const JsonTimeSeriesPoint = struct {
    hour_epoch: i64 = 0,
    count: i64 = 0,
    fatal_count: i64 = 0,
};

// ============================================================================
// State
// ============================================================================

var error_groups: std.array_list.Managed(ErrorEvent) = undefined;
var alloc: std.mem.Allocator = undefined;

pub var loading: bool = false;
pub var fetch_error: ?[]const u8 = null;

pub var filter_severity: ?Severity = null;
pub var filter_resolved: ?bool = null;
pub var filter_search: []const u8 = "";
pub var sort_by: SortField = .last_seen;
pub var sort_desc: bool = true;

pub const SortField = enum { last_seen, first_seen, occurrences, severity };

pub var selected_error: ?*ErrorEvent = null;
pub var selected_index: ?usize = null;
/// On a phone the list and the detail take the screen in turn: the
/// detail once an error is tapped, the list again on Back.
pub var phone_detail: bool = false;

// StackTrace tree component
pub var st: StackTrace = undefined;
var node_storage: std.array_list.Managed(StackNode) = undefined;
var root_node: StackNode = empty_root;

const empty_root = StackNode{
    .name = "(no error selected)",
    .file = "",
    .line = 0,
    .samples = 0,
    .self_samples = 0,
};

// Time-series for dashboard chart
pub var timeseries_counts: [24]Chart.Point = undefined;
pub var timeseries_fatal: [24]Chart.Point = undefined;
pub var timeseries_len: usize = 0;
pub var timeseries_loaded: bool = false;
/// Counts the timeseries answers, so the chart redraws for each new one.
pub var timeseries_generation: u32 = 0;

// ============================================================================
// Lifecycle
// ============================================================================

pub fn init(allocator: std.mem.Allocator) void {
    alloc = allocator;
    error_groups = std.array_list.Managed(ErrorEvent).init(allocator);
    node_storage = std.array_list.Managed(StackNode).init(allocator);

    const width: f32 = Vapor.lib.browser_width;

    st = StackTrace.init(allocator, .{
        .mode = .tree,
        .width = @intFromFloat(width),
        .height = 600,
    });
    st.setRoot(&empty_root);
    st.build() catch unreachable;

    for (0..24) |i| {
        timeseries_counts[i] = .{ .x = @floatFromInt(i + 1), .y = 0 };
        timeseries_fatal[i] = .{ .x = @floatFromInt(i + 1), .y = 0 };
    }
    // The page fetches on opening (ErrorDashboard's onMount), not here: a
    // fetch at start-up that failed left the page empty until a reload.
}

// ============================================================================
// Fetch: Error Groups
// ============================================================================

const fetch = Vapor.fetch;

pub fn fetchErrorGroups() void {
    loading = true;
    fetch_error = null;
    fetch(backend.url("/errors/groups"), .{
        .method = .GET,
        .use_credentials = true,
    }).handle(handleGroupsResponse, .{});
}

fn handleGroupsResponse(response: Vapor.Fetch.Result) void {
    loading = false;
    switch (response) {
        .ok => |resp| parseGroupsResponse(resp.body),
        .err => |resp| {
            fetch_error = "The errors could not be loaded: the backend did not answer.";
            std.log.err("ErrorStore fetch failed: {s}", .{resp.body});
        },
    }
}

fn parseGroupsResponse(body: []const u8) void {
    // The group shown stays shown across a refetch, while it is still there.
    // Its id is in `alloc`, which outlives the list.
    const selected_id: ?[]const u8 = if (selected_error) |e| e.id else null;
    error_groups.clearRetainingCapacity();
    selected_error = null;
    selected_index = null;

    std.log.info("{s}", .{body});

    const parsed = std.json.parseFromSlice(
        []const JsonErrorGroup,
        alloc,
        body,
        .{ .ignore_unknown_fields = true },
    ) catch |err| {
        fetch_error = "Failed to parse error groups JSON";
        std.log.err("ErrorStore JSON parse error: {any}", .{err});
        return;
    };
    defer parsed.deinit();

    for (parsed.value) |group| {
        const event = groupToEvent(group);
        error_groups.append(event) catch unreachable;
    }

    std.log.info("ErrorStore: loaded {d} error groups", .{error_groups.items.len});

    if (error_groups.items.len > 0) {
        var index: usize = 0;
        if (selected_id) |id| for (error_groups.items, 0..) |g, i| {
            if (std.mem.eql(u8, g.id, id)) index = i;
        };
        selected_index = index;
        selected_error = &error_groups.items[index];
        fetchGroupDetail(&error_groups.items[index]);
    }
}

fn groupToEvent(g: JsonErrorGroup) ErrorEvent {
    const first_seen_secs = std.fmt.parseInt(i64, g.first_seen, 10) catch 0;
    const last_seen_secs = std.fmt.parseInt(i64, g.last_seen, 10) catch 0;
    const first_seen_ms = first_seen_secs * 1000;
    const last_seen_ms = last_seen_secs * 1000;

    const severity: Severity = if (g.is_wasm_trap) .fatal else .error_;
    const status = parseStatus(g.status);

    const title = if (g.crash_function) |func|
        Vapor.fmtArena("{s} in {s}", .{ g.error_type, func }, .persist)
    else
        alloc.dupe(u8, g.error_type) catch unreachable;

    // Build route display: prefer the denormalized route, fall back to crash_file:crash_line
    const route = if (g.route) |r|
        alloc.dupe(u8, r) catch unreachable
    else if (g.crash_file) |file| blk: {
        if (g.crash_line) |line| {
            break :blk Vapor.fmtArena("{s}:{d}", .{ file, line }, .persist);
        }
        break :blk alloc.dupe(u8, file) catch unreachable;
    } else "";

    const occ_count: u32 = if (g.occurrence_count >= 0)
        @intCast(@min(g.occurrence_count, std.math.maxInt(u32)))
    else
        0;

    return .{
        .id = alloc.dupe(u8, g.id) catch unreachable,
        .fingerprint = alloc.dupe(u8, g.fingerprint) catch unreachable,
        .title = title,
        .message = alloc.dupe(u8, g.message) catch unreachable,
        .severity = severity,
        .status = status,
        .timestamp = last_seen_ms,
        .occurrence_count = occ_count,
        .first_seen = first_seen_ms,
        .last_seen = last_seen_ms,
        .crash_function = if (g.crash_function) |f| alloc.dupe(u8, f) catch unreachable else "",
        .crash_file = if (g.crash_file) |f| alloc.dupe(u8, f) catch unreachable else "",
        .crash_line = if (g.crash_line) |l| @intCast(@max(l, 0)) else 0,
        .is_wasm_trap = g.is_wasm_trap,
        .route = route,
        .environment = if (g.environment) |e| alloc.dupe(u8, e) catch unreachable else "",
        .release = if (g.release) |r| alloc.dupe(u8, r) catch unreachable else "",
        .resolved = status == .resolved,
        .ignored = status == .ignored,
    };
}

fn parseStatus(s: []const u8) Status {
    if (std.mem.eql(u8, s, "resolved")) return .resolved;
    if (std.mem.eql(u8, s, "ignored")) return .ignored;
    if (std.mem.eql(u8, s, "regressed")) return .regressed;
    return .unresolved;
}

// ============================================================================
// Fetch: Stack Frames + Trace Events (on-demand per group)
// ============================================================================

pub fn fetchGroupDetail(err: *ErrorEvent) void {
    if (!err.frames_loaded) {
        const frames_url = Vapor.fmtArena(
            "/errors/groups/{s}/frames",
            .{err.id},
            .frame,
        );
        fetch(backend.url(frames_url), .{ .method = .GET, .use_credentials = true })
            .handle(handleFramesResponse, .{});
    } else {
        buildStackTree(err);
    }

    if (!err.events_loaded) {
        const events_url = Vapor.fmtArena(
            "/errors/groups/{s}/events",
            .{err.id},
            .frame,
        );
        fetch(backend.url(events_url), .{ .method = .GET, .use_credentials = true })
            .handle(handleEventsResponse, .{});
    }

    if (!err.request_loaded) {
        fetch(backend.url(Vapor.fmtArena("/errors/groups/{s}/request", .{err.id}, .frame)), .{ .method = .GET, .use_credentials = true })
            .handle(handleRequestResponse, .{err.id});
    }
}

/// The request behind the group's latest report that had one, or `null`:
/// its method, URL, body, status and time (reverb-errors keeps no headers).
/// For the request tab, its replay, and the API tester.
fn handleRequestResponse(response: Vapor.Fetch.Result, group_id: []const u8) void {
    const body = switch (response) {
        .ok => |resp| resp.body,
        .err => |resp| {
            std.log.err("Failed to fetch the request: {s}", .{resp.body});
            return;
        },
    };
    const err = for (error_groups.items) |*g| {
        if (std.mem.eql(u8, g.id, group_id)) break g;
    } else return;
    err.request_loaded = true;
    const Json = struct {
        method: []const u8 = "GET",
        url: []const u8 = "",
        body: ?[]const u8 = null,
        status_code: ?u32 = null,
        elapsed_ms: ?i64 = null,
    };
    const parsed = std.json.parseFromSliceLeaky(?Json, alloc, body, .{ .ignore_unknown_fields = true }) catch return;
    const req = parsed orelse return;
    err.request = .{
        .method = std.meta.stringToEnum(Method, req.method) orelse .GET,
        .url = alloc.dupe(u8, req.url) catch return,
        .body = if (req.body) |b| alloc.dupe(u8, b) catch return else "",
        .status_code = req.status_code,
        .elapsed_ms = req.elapsed_ms,
    };
}

fn handleFramesResponse(response: Vapor.Fetch.Result) void {
    const err = selected_error orelse return;
    switch (response) {
        .ok => |resp| {
            const parsed = std.json.parseFromSlice(
                []const JsonStackFrame,
                alloc,
                resp.body,
                .{ .ignore_unknown_fields = true },
            ) catch {
                std.log.err("Failed to parse stack frames", .{});
                return;
            };
            defer parsed.deinit();

            var frames = Vapor.Array(StackFrame).init(alloc);
            for (parsed.value) |jf| {
                frames.append(.{
                    .function = alloc.dupe(u8, jf.function_name orelse "") catch unreachable,
                    .file = alloc.dupe(u8, jf.file orelse "") catch unreachable,
                    .line = if (jf.line) |l| @intCast(@max(l, 0)) else 0,
                    .column = if (jf.col) |c| @intCast(@max(c, 0)) else 0,
                    .frame_type = alloc.dupe(u8, jf.frame_type) catch unreachable,
                    .wasm_function_index = jf.wasm_function_index,
                    .wasm_offset = alloc.dupe(u8, jf.wasm_offset orelse "") catch unreachable,
                    .is_app_code = !std.mem.startsWith(u8, jf.file orelse "", "lib/"),
                }) catch unreachable;
            }

            err.stack_frames = frames.items;
            err.frames_loaded = true;
            buildStackTree(err);
        },
        .err => |resp| {
            std.log.err("Failed to fetch frames: {s}", .{resp.body});
        },
    }
}

fn handleEventsResponse(response: Vapor.Fetch.Result) void {
    const err = selected_error orelse return;
    switch (response) {
        .ok => |resp| {
            std.log.info("handleEventsResponse {s}", .{resp.body});
            const parsed = std.json.parseFromSlice(
                []const JsonTraceEvent,
                alloc,
                resp.body,
                .{ .ignore_unknown_fields = true },
            ) catch {
                std.log.err("Failed to parse trace events", .{});
                return;
            };
            defer parsed.deinit();

            var events = Vapor.Array(TraceEvent).init(alloc);
            for (parsed.value) |je| {
                var args = Vapor.Array([]const u8).init(alloc);
                if (je.serialized_args) |je_args| {
                    for (je_args) |arg| {
                        args.append(alloc.dupe(u8, arg) catch "{}") catch unreachable;
                    }
                }
                events.append(.{
                    .event_type = alloc.dupe(u8, je.event_type) catch unreachable,
                    .element_id = alloc.dupe(u8, je.element_id orelse "") catch unreachable,
                    .serialized_args = args.items,
                    .timestamp = std.fmt.parseInt(i64, je.timestamp orelse "0", 10) catch 0,
                    .delta_ms = je.delta_ms orelse 0,
                }) catch unreachable;
            }

            err.trace_events = events.items;
            err.events_loaded = true;
        },
        .err => |resp| {
            std.log.err("Failed to fetch events: {s}", .{resp.body});
        },
    }
}

/// The latest report's callback arguments, as JSON.
fn fetchCallbackArgs(err: *ErrorEvent) void {
    const args_url = Vapor.fmtArena("/errors/groups/{s}/args", .{err.id}, .frame);
    fetch(backend.url(args_url), .{ .method = .GET, .use_credentials = true })
        .handle(handleCallbackArgs, .{});
}

fn handleCallbackArgs(response: Vapor.Fetch.Result) void {
    Vapor.arena(.persist).free(ErrorDetailPanel.current_args);
    switch (response) {
        .ok => |resp| ErrorDetailPanel.current_args = Vapor.dupe(resp.body, .persist),
        .err => |resp| std.log.err("Failed to fetch args: {s}", .{resp.body}),
    }
}

// ============================================================================
// StackNode tree builder
// ============================================================================

fn buildStackTree(err: *ErrorEvent) void {
    const frames = err.stack_frames;
    if (frames.len == 0) {
        root_node = empty_root;
        st.setRoot(&root_node);
        st.build() catch unreachable;
        return;
    }

    node_storage.clearRetainingCapacity();
    const total = frames.len;

    for (frames) |frame| {
        node_storage.append(.{
            .name = if (frame.function.len > 0) frame.function else "(anonymous)",
            .file = if (frame.file.len > 0) frame.file else null,
            .line = if (frame.line > 0) frame.line else null,
            .samples = @intCast(total),
            .self_samples = 0,
        }) catch unreachable;
    }

    // Crash site gets self_samples
    if (node_storage.items.len > 0) {
        node_storage.items[0].self_samples = @intCast(total);
    }

    // Wire: frame[i]'s child is frame[i-1] (closer to crash)
    var i: usize = total;
    while (i > 1) {
        i -= 1;
        node_storage.items[i].children = node_storage.items[i - 1 .. i];
    }

    for (node_storage.items) |*node| {
        node.samples = @intCast(total);
    }

    root_node = node_storage.items[total - 1];
    st.setRoot(&root_node);
    st.build() catch unreachable;
}

// ============================================================================
// Fetch: Time Series
// ============================================================================

pub fn fetchTimeSeries() void {
    fetch(backend.url("/errors/timeseries"), .{
        .method = .GET,
        .use_credentials = true,
    }).handle(handleTimeSeriesResponse, .{});
}

fn handleTimeSeriesResponse(response: Vapor.Fetch.Result) void {
    switch (response) {
        .ok => |resp| {
            const parsed = std.json.parseFromSlice(
                []const JsonTimeSeriesPoint,
                alloc,
                resp.body,
                .{ .ignore_unknown_fields = true },
            ) catch {
                std.log.err("Failed to parse timeseries", .{});
                return;
            };
            defer parsed.deinit();

            for (0..24) |i| {
                timeseries_counts[i] = .{ .x = @floatFromInt(i + 1), .y = 0 };
                timeseries_fatal[i] = .{ .x = @floatFromInt(i + 1), .y = 0 };
            }

            timeseries_len = @min(parsed.value.len, 24);
            for (parsed.value, 0..) |pt, i| {
                if (i >= 24) break;
                timeseries_counts[i] = .{ .x = @floatFromInt(i + 1), .y = @floatFromInt(pt.count) };
                timeseries_fatal[i] = .{ .x = @floatFromInt(i + 1), .y = @floatFromInt(pt.fatal_count) };
            }

            timeseries_loaded = true;
            timeseries_generation +%= 1;
        },
        .err => |resp| {
            std.log.err("Timeseries fetch failed: {s}", .{resp.body});
        },
    }
}

pub fn getTimeSeriesPoints() []const Chart.Point {
    if (timeseries_len == 0) return &timeseries_counts;
    return timeseries_counts[0..@max(timeseries_len, 1)];
}

pub fn getTimeSeriesFatalPoints() []const Chart.Point {
    if (timeseries_len == 0) return &timeseries_fatal;
    return timeseries_fatal[0..@max(timeseries_len, 1)];
}

// ============================================================================
// Status mutations
// ============================================================================

pub fn resolveError(err: *ErrorEvent) void {
    updateStatusCall(err, "resolved");
}

pub fn unresolveError(err: *ErrorEvent) void {
    updateStatusCall(err, "unresolved");
}

pub fn ignoreError(err: *ErrorEvent) void {
    const new_status: []const u8 = if (err.status == .ignored) "unresolved" else "ignored";
    updateStatusCall(err, new_status);
}

fn updateStatusCall(err: *ErrorEvent, new_status: []const u8) void {
    const url_str = Vapor.fmtArena(
        "/errors/groups/{s}/status?status={s}",
        .{ err.id, new_status },
        .frame,
    );
    err.status = parseStatus(new_status);
    err.resolved = err.status == .resolved;
    err.ignored = err.status == .ignored;
    fetch(backend.url(url_str), .{ .method = .POST, .use_credentials = true })
        .handle(handleStatusResponse, .{});
}

fn handleStatusResponse(response: Vapor.Fetch.Result) void {
    switch (response) {
        .ok => {},
        .err => |resp| {
            std.log.err("Failed to update status: {s}", .{resp.body});
            fetchErrorGroups();
        },
    }
}

// ============================================================================
// Delete
// ============================================================================

pub fn deleteError(err: *ErrorEvent) void {
    const url_str = Vapor.fmtArena(
        "/errors/groups/{s}",
        .{err.id},
        .frame,
    );

    for (error_groups.items, 0..) |*e, i| {
        if (std.mem.eql(u8, e.id, err.id)) {
            _ = error_groups.orderedRemove(i);
            if (selected_index != null and selected_index.? == i) {
                selected_error = null;
                selected_index = null;
                if (error_groups.items.len > 0) {
                    const new_idx = @min(i, error_groups.items.len - 1);
                    selected_index = new_idx;
                    selected_error = &error_groups.items[new_idx];
                    fetchGroupDetail(&error_groups.items[new_idx]);
                } else {
                    root_node = empty_root;
                    st.setRoot(&root_node);
                    st.build() catch unreachable;
                }
            }
            break;
        }
    }

    fetch(backend.url(url_str), .{ .method = .DELETE, .use_credentials = true })
        .handle(handleDeleteResponse, .{});
}

pub fn clearAllResolved() void {
    var i: usize = 0;
    while (i < error_groups.items.len) {
        if (error_groups.items[i].resolved) {
            _ = error_groups.orderedRemove(i);
        } else {
            i += 1;
        }
    }
    selected_error = null;
    selected_index = null;

    fetch(backend.url("/errors/groups/resolved"), .{
        .method = .DELETE,
        .use_credentials = true,
    }).handle(handleDeleteResponse, .{});
}

fn handleDeleteResponse(response: Vapor.Fetch.Result) void {
    switch (response) {
        .ok => {},
        .err => |resp| {
            std.log.err("Delete failed: {s}", .{resp.body});
            fetchErrorGroups();
        },
    }
}

// ============================================================================
// Public API
// ============================================================================

pub fn items() []ErrorEvent {
    return error_groups.items;
}

pub fn count() usize {
    return error_groups.items.len;
}

pub fn reportError(event: ErrorEvent) void {
    for (error_groups.items) |*existing| {
        if (std.mem.eql(u8, existing.title, event.title)) {
            existing.occurrence_count += 1;
            existing.last_seen = event.timestamp;
            return;
        }
    }
    error_groups.insert(0, event) catch unreachable;
}

pub fn filteredItems() []ErrorEvent {
    const frame = Vapor.arena(.frame);
    var result = Vapor.Array(ErrorEvent).init(frame);

    for (error_groups.items) |e| {
        if (filter_severity) |sev| {
            if (e.severity != sev) continue;
        }
        if (filter_resolved) |res| {
            if (e.resolved != res) continue;
        }
        if (filter_search.len > 0) {
            const has_title = std.ascii.indexOfIgnoreCase(e.title, filter_search) != null;
            const has_msg = std.ascii.indexOfIgnoreCase(e.message, filter_search) != null;
            const has_route = std.ascii.indexOfIgnoreCase(e.route, filter_search) != null;
            const has_env = std.ascii.indexOfIgnoreCase(e.environment, filter_search) != null;
            if (!has_title and !has_msg and !has_route and !has_env) continue;
        }
        result.append(e) catch unreachable;
    }

    const items_slice = result.items;
    std.sort.heap(ErrorEvent, items_slice, {}, struct {
        fn lessThan(_: void, a: ErrorEvent, b: ErrorEvent) bool {
            return switch (sort_by) {
                .last_seen => a.last_seen > b.last_seen,
                .first_seen => a.first_seen > b.first_seen,
                .occurrences => a.occurrence_count > b.occurrence_count,
                .severity => @intFromEnum(a.severity) < @intFromEnum(b.severity),
            };
        }
    }.lessThan);

    return items_slice;
}

pub fn selectErrorById(err_id: []const u8) void {
    for (error_groups.items, 0..) |*e, i| {
        if (std.mem.eql(u8, e.id, err_id)) {
            selected_index = i;
            selected_error = e;
            fetchGroupDetail(e);
            fetchCallbackArgs(e);
            break;
        }
    }
}

pub fn selectError(err: *ErrorEvent) void {
    for (error_groups.items, 0..) |*e, i| {
        if (std.mem.eql(u8, e.id, err.id)) {
            selected_index = i;
            selected_error = e;
            fetchGroupDetail(e);
            fetchCallbackArgs(e);
            break;
        }
    }
    Vapor.lib.store("selected_error", err.id);
}

pub fn hasReplayableRequest(err: *const ErrorEvent) bool {
    if (err.request) |req| {
        return req.url.len > 0;
    }
    return false;
}

// ============================================================================
// Stats
// ============================================================================

pub fn unresolvedCount() u32 {
    var n: u32 = 0;
    for (error_groups.items) |e| {
        if (!e.resolved and !e.ignored) n += 1;
    }
    return n;
}

pub fn fatalCount() u32 {
    var n: u32 = 0;
    for (error_groups.items) |e| {
        if (e.severity == .fatal and !e.resolved) n += 1;
    }
    return n;
}

pub fn totalOccurrences() u32 {
    var n: u32 = 0;
    for (error_groups.items) |e| {
        n += e.occurrence_count;
    }
    return n;
}

pub fn errorsInLast24h() u32 {
    const now = Vapor.Kit.milliTimestamp();
    const cutoff = now - (24 * 60 * 60 * 1000);
    var n: u32 = 0;
    for (error_groups.items) |e| {
        if (e.last_seen >= cutoff) n += 1;
    }
    return n;
}

pub fn regressedCount() u32 {
    var n: u32 = 0;
    for (error_groups.items) |e| {
        if (e.status == .regressed) n += 1;
    }
    return n;
}
