const std = @import("std");
const Vapor = @import("vapor");
const RequestStore = @import("../ryven/RequestStore.zig");

// ── Types ────────────────────────────────────────────────────────────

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
            .fatal => .hex("#dc2626"),
            .error_ => .hex("#ef4444"),
            .warning => .hex("#f59e0b"),
            .info => .hex("#3b82f6"),
        };
    }
};

pub const Method = @import("../ryven/RequestStore.zig").Method;

pub const StackFrame = struct {
    file: []const u8 = "",
    function: []const u8 = "",
    line: u32 = 0,
    column: u32 = 0,
    context_lines: []const []const u8 = &.{},
    is_app_code: bool = true,
};

pub const RequestSnapshot = struct {
    method: Method = .GET,
    url: []const u8 = "",
    headers: []const Header = &.{},
    body: []const u8 = "",
    auth_token: []const u8 = "",
    environment: []const u8 = "production",
};

pub const ResponseSnapshot = struct {
    status_code: u32 = 0,
    body: []const u8 = "",
    headers: []const Header = &.{},
    elapsed_ms: i64 = 0,
};

pub const Header = RequestStore.Header;

pub const ErrorEvent = struct {
    id: []const u8 = "",
    title: []const u8 = "",
    message: []const u8 = "",
    severity: Severity = .error_,
    timestamp: i64 = 0,
    occurrence_count: u32 = 1,
    first_seen: i64 = 0,
    last_seen: i64 = 0,

    // Stack trace
    stack_frames: []const StackFrame = &.{},

    // Associated HTTP request (the moat — links error to reproducible request)
    request: ?RequestSnapshot = null,
    response: ?ResponseSnapshot = null,

    // Metadata
    route: []const u8 = "",
    handler: []const u8 = "",
    middleware: []const u8 = "",
    environment: []const u8 = "production",
    release: []const u8 = "",
    user_id: []const u8 = "",
    tags: []const []const u8 = &.{},

    // Status
    resolved: bool = false,
    ignored: bool = false,
    assigned_to: []const u8 = "",
};

// ── Serialization Types ──────────────────────────────────────────────

const SerializedHeader = struct {
    key: []const u8 = "",
    value: []const u8 = "",
};

const SerializedFrame = struct {
    file: []const u8 = "",
    function: []const u8 = "",
    line: u32 = 0,
    column: u32 = 0,
    is_app_code: bool = true,
};

const SerializedRequest = struct {
    method: []const u8 = "GET",
    url: []const u8 = "",
    headers: []const SerializedHeader = &.{},
    body: []const u8 = "",
    auth_token: []const u8 = "",
    environment: []const u8 = "production",
};

const SerializedResponse = struct {
    status_code: u32 = 0,
    body: []const u8 = "",
    headers: []const SerializedHeader = &.{},
    elapsed_ms: i64 = 0,
};

const SerializedError = struct {
    id: []const u8 = "",
    title: []const u8 = "",
    message: []const u8 = "",
    severity: []const u8 = "ERROR",
    timestamp: i64 = 0,
    occurrence_count: u32 = 1,
    first_seen: i64 = 0,
    last_seen: i64 = 0,
    stack_frames: []const SerializedFrame = &.{},
    request: ?SerializedRequest = null,
    response: ?SerializedResponse = null,
    route: []const u8 = "",
    handler: []const u8 = "",
    middleware: []const u8 = "",
    environment: []const u8 = "production",
    release: []const u8 = "",
    user_id: []const u8 = "",
    tags: []const []const u8 = &.{},
    resolved: bool = false,
    ignored: bool = false,
    assigned_to: []const u8 = "",
};

const JsonErrors = struct {
    errors: []const SerializedError = &.{},
};

// ── State ────────────────────────────────────────────────────────────

var errors: std.array_list.Managed(ErrorEvent) = undefined;
var allocator: std.mem.Allocator = undefined;
var buffer: [65536]u8 = undefined;

// Filters
pub var filter_severity: ?Severity = null;
pub var filter_resolved: ?bool = null;
pub var filter_search: []const u8 = "";
pub var sort_by: SortField = .last_seen;
pub var sort_desc: bool = true;

pub const SortField = enum {
    last_seen,
    first_seen,
    occurrences,
    severity,
};

// Selected error for detail view
pub var selected_error: ?*ErrorEvent = null;
pub var selected_index: ?usize = null;

// ── Lifecycle ────────────────────────────────────────────────────────

const STORAGE_KEY = "ryven.errors";

const Opaque = @import("../../components/Opaque.zig");
const StackTrace = Opaque.StackTrace;
const StackNode = Opaque.StackNode;
pub var st: StackTrace = undefined;

// ============ Sample Data ============
const parse_headers = StackNode{ .name = "parseHeaders", .file = "src/http/parser.zig", .line = 45, .samples = 30, .self_samples = 30 };
const parse_body = StackNode{ .name = "parseBody", .file = "src/http/parser.zig", .line = 112, .samples = 25, .self_samples = 25 };
const auth_verify = StackNode{ .name = "Auth.verify", .file = "src/auth.zig", .line = 55, .samples = 20, .self_samples = 20 };
const serialize = StackNode{ .name = "serialize", .file = "src/json.zig", .line = 78, .samples = 15, .self_samples = 15 };
const gc_collect = StackNode{ .name = "GC.collect", .file = "src/gc.zig", .line = 90, .samples = 40, .self_samples = 40 };
const logger_flush = StackNode{ .name = "Logger.flush", .file = "src/log.zig", .line = 67, .samples = 25, .self_samples = 25 };

const router_dispatch = StackNode{
    .name = "Router.dispatch",
    .file = "src/http/router.zig",
    .line = 89,
    .samples = 55,
    .self_samples = 0,
    .children = &[_]StackNode{ parse_headers, parse_body },
};

const middleware_run = StackNode{
    .name = "Middleware.run",
    .file = "src/http/middleware.zig",
    .line = 31,
    .samples = 20,
    .self_samples = 0,
    .children = &[_]StackNode{auth_verify},
};

const response_send = StackNode{
    .name = "Response.send",
    .file = "src/http/response.zig",
    .line = 44,
    .samples = 15,
    .self_samples = 0,
    .children = &[_]StackNode{serialize},
};

const handle_request = StackNode{
    .name = "handleRequest",
    .file = "src/http/handler.zig",
    .line = 23,
    .samples = 90,
    .self_samples = 0,
    .children = &[_]StackNode{ router_dispatch, middleware_run, response_send },
};

const timer_expired = StackNode{
    .name = "Timer.processExpired",
    .file = "src/io/timer.zig",
    .line = 45,
    .samples = 40,
    .self_samples = 0,
    .children = &[_]StackNode{gc_collect},
};

const signal_handle = StackNode{
    .name = "Signal.handle",
    .file = "src/io/signal.zig",
    .line = 12,
    .samples = 25,
    .self_samples = 0,
    .children = &[_]StackNode{logger_flush},
};

const io_run = StackNode{
    .name = "io.run",
    .file = "src/io/loop.zig",
    .line = 118,
    .samples = 155,
    .self_samples = 0,
    .children = &[_]StackNode{ handle_request, timer_expired, signal_handle },
};

const root = StackNode{
    .name = "main",
    .file = "src/main.zig",
    .line = 42,
    .samples = 160,
    .self_samples = 5,
    .children = &[_]StackNode{io_run},
};

// ============ Usage ============

pub fn init(alloc: std.mem.Allocator) void {
    allocator = alloc;
    errors = std.array_list.Managed(ErrorEvent).init(alloc);
    const width: f32 = Vapor.lib.browser_width;
    loadFromStorage();
    // Build tree programmatically or parse indented text
    // ============ Usage ============
    st = StackTrace.init(allocator, .{
        .mode = .tree, // or .flame
        .width = @intFromFloat(width),
        .height = 600,
    });
    st.setRoot(&root);
    st.build() catch unreachable;
}

fn loadFromStorage() void {
    const json = Vapor.lib.getStore([]const u8, STORAGE_KEY) orelse "";
    const parsed: ?std.json.Parsed(JsonErrors) = std.json.parseFromSlice(
        JsonErrors,
        allocator,
        json,
        .{},
    ) catch |err| blk: {
        std.log.err("Failed to parse errors: {any}", .{err});
        break :blk null;
    };

    if (parsed) |p| {
        defer p.deinit();
        for (p.value.errors) |se| {
            errors.append(deserializeError(se)) catch unreachable;
        }
    }

    // If empty, load demo data for development
    if (errors.items.len == 0) {
        loadDemoData();
    }

    if (Vapor.lib.getStore([]const u8, "selected_error")) |err_id| {
        selectErrorById(err_id);
    }
}

fn deserializeError(se: SerializedError) ErrorEvent {
    var frame_list = Vapor.Array(StackFrame).init(allocator);
    for (se.stack_frames) |sf| {
        frame_list.append(.{
            .file = allocator.dupe(u8, sf.file) catch unreachable,
            .function = allocator.dupe(u8, sf.function) catch unreachable,
            .line = sf.line,
            .column = sf.column,
            .is_app_code = sf.is_app_code,
        }) catch unreachable;
    }

    var req_snap: ?RequestSnapshot = null;
    if (se.request) |sr| {
        var hdrs = Vapor.Array(Header).init(allocator);
        for (sr.headers) |h| {
            hdrs.append(.{
                .key = allocator.dupe(u8, h.key) catch unreachable,
                .value = allocator.dupe(u8, h.value) catch unreachable,
            }) catch unreachable;
        }
        req_snap = .{
            .method = parseMethod(sr.method),
            .url = allocator.dupe(u8, sr.url) catch unreachable,
            .headers = hdrs.items,
            .body = allocator.dupe(u8, sr.body) catch unreachable,
            .auth_token = allocator.dupe(u8, sr.auth_token) catch unreachable,
            .environment = allocator.dupe(u8, sr.environment) catch unreachable,
        };
    }

    var resp_snap: ?ResponseSnapshot = null;
    if (se.response) |sr| {
        var hdrs = Vapor.Array(Header).init(allocator);
        for (sr.headers) |h| {
            hdrs.append(.{
                .key = allocator.dupe(u8, h.key) catch unreachable,
                .value = allocator.dupe(u8, h.value) catch unreachable,
            }) catch unreachable;
        }
        resp_snap = .{
            .status_code = sr.status_code,
            .body = allocator.dupe(u8, sr.body) catch unreachable,
            .headers = hdrs.items,
            .elapsed_ms = sr.elapsed_ms,
        };
    }

    var tag_list = Vapor.Array([]const u8).init(allocator);
    for (se.tags) |t| {
        tag_list.append(allocator.dupe(u8, t) catch unreachable) catch unreachable;
    }

    return .{
        .id = allocator.dupe(u8, se.id) catch unreachable,
        .title = allocator.dupe(u8, se.title) catch unreachable,
        .message = allocator.dupe(u8, se.message) catch unreachable,
        .severity = parseSeverity(se.severity),
        .timestamp = se.timestamp,
        .occurrence_count = se.occurrence_count,
        .first_seen = se.first_seen,
        .last_seen = se.last_seen,
        .stack_frames = frame_list.items,
        .request = req_snap,
        .response = resp_snap,
        .route = allocator.dupe(u8, se.route) catch unreachable,
        .handler = allocator.dupe(u8, se.handler) catch unreachable,
        .middleware = allocator.dupe(u8, se.middleware) catch unreachable,
        .environment = allocator.dupe(u8, se.environment) catch unreachable,
        .release = allocator.dupe(u8, se.release) catch unreachable,
        .user_id = allocator.dupe(u8, se.user_id) catch unreachable,
        .tags = tag_list.items,
        .resolved = se.resolved,
        .ignored = se.ignored,
        .assigned_to = allocator.dupe(u8, se.assigned_to) catch unreachable,
    };
}

fn parseMethod(s: []const u8) Method {
    if (std.mem.eql(u8, s, "POST")) return .POST;
    if (std.mem.eql(u8, s, "PUT")) return .PUT;
    if (std.mem.eql(u8, s, "DELETE")) return .DELETE;
    if (std.mem.eql(u8, s, "PATCH")) return .PATCH;
    return .GET;
}

fn parseSeverity(s: []const u8) Severity {
    if (std.mem.eql(u8, s, "FATAL")) return .fatal;
    if (std.mem.eql(u8, s, "WARN")) return .warning;
    if (std.mem.eql(u8, s, "INFO")) return .info;
    return .error_;
}

// ── Public API ───────────────────────────────────────────────────────

/// Called by the framework's error middleware to report a caught error.
pub fn reportError(event: ErrorEvent) void {
    // Check if this is a duplicate (same title + route) and merge
    for (errors.items) |*existing| {
        if (std.mem.eql(u8, existing.title, event.title) and
            std.mem.eql(u8, existing.route, event.route))
        {
            existing.occurrence_count += 1;
            existing.last_seen = event.timestamp;
            // Update stack trace and request to the latest
            existing.stack_frames = event.stack_frames;
            existing.request = event.request;
            existing.response = event.response;
            persist();
            return;
        }
    }

    // New unique error — prepend
    errors.insert(0, event) catch unreachable;
    persist();
}

pub fn items() []ErrorEvent {
    return errors.items;
}

pub fn count() usize {
    return errors.items.len;
}

/// Returns filtered + sorted errors for the list view.
pub fn filteredItems() []ErrorEvent {
    const frame = Vapor.arena(.frame);
    var result = Vapor.Array(ErrorEvent).init(frame);

    for (errors.items) |e| {
        // Apply severity filter
        if (filter_severity) |sev| {
            if (e.severity != sev) continue;
        }
        // Apply resolved filter
        if (filter_resolved) |res| {
            if (e.resolved != res) continue;
        }
        // Apply search filter
        if (filter_search.len > 0) {
            const has_title = std.ascii.indexOfIgnoreCase(e.title, filter_search) != null;
            const has_msg = std.ascii.indexOfIgnoreCase(e.message, filter_search) != null;
            const has_route = std.ascii.indexOfIgnoreCase(e.route, filter_search) != null;
            if (!has_title and !has_msg and !has_route) continue;
        }
        result.append(e) catch unreachable;
    }

    // Sort (in-place on frame-allocated slice is fine)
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
    // Find the index in the main array
    for (errors.items, 0..) |*e, i| {
        if (std.mem.eql(u8, e.id, err_id)) {
            selected_index = i;
            selected_error = e;
            break;
        }
    }
}

pub fn selectError(err: *ErrorEvent) void {
    // Find the index in the main array
    for (errors.items, 0..) |*e, i| {
        if (std.mem.eql(u8, e.id, err.id)) {
            selected_index = i;
            selected_error = e;
            break;
        }
    }
    Vapor.lib.store("selected_error", err.id);
}

pub fn resolveError(err: *ErrorEvent) void {
    err.resolved = true;
    persist();
}

pub fn unresolveError(err: *ErrorEvent) void {
    err.resolved = false;
    persist();
}

pub fn ignoreError(err: *ErrorEvent) void {
    err.ignored = !err.ignored;
    persist();
}

pub fn deleteError(err: *ErrorEvent) void {
    for (errors.items, 0..) |*e, i| {
        if (std.mem.eql(u8, e.id, err.id)) {
            _ = errors.orderedRemove(i);
            if (selected_error != null and selected_index != null and selected_index.? == i) {
                selected_error = null;
                selected_index = null;
            }
            break;
        }
    }
    persist();
}

pub fn clearAllResolved() void {
    var i: usize = 0;
    while (i < errors.items.len) {
        if (errors.items[i].resolved) {
            _ = errors.orderedRemove(i);
        } else {
            i += 1;
        }
    }
    selected_error = null;
    selected_index = null;
    persist();
}

/// Returns whether this error has an associated HTTP request that can be replayed.
pub fn hasReplayableRequest(err: *const ErrorEvent) bool {
    if (err.request) |req| {
        return req.url.len > 0;
    }
    return false;
}

// ── Stats (for dashboard summary cards) ──────────────────────────────

pub fn unresolvedCount() u32 {
    var n: u32 = 0;
    for (errors.items) |e| {
        if (!e.resolved and !e.ignored) n += 1;
    }
    return n;
}

pub fn fatalCount() u32 {
    var n: u32 = 0;
    for (errors.items) |e| {
        if (e.severity == .fatal and !e.resolved) n += 1;
    }
    return n;
}

pub fn totalOccurrences() u32 {
    var n: u32 = 0;
    for (errors.items) |e| {
        n += e.occurrence_count;
    }
    return n;
}

pub fn errorsInLast24h() u32 {
    const now = std.time.milliTimestamp();
    const cutoff = now - (24 * 60 * 60 * 1000);
    var n: u32 = 0;
    for (errors.items) |e| {
        if (e.last_seen >= cutoff) n += 1;
    }
    return n;
}

// ── Persistence ──────────────────────────────────────────────────────

fn persist() void {
    const frame = Vapor.arena(.frame);
    var serialized = Vapor.Array(SerializedError).init(frame);

    for (errors.items) |e| {
        var ser_frames = Vapor.Array(SerializedFrame).init(frame);
        for (e.stack_frames) |f| {
            ser_frames.append(.{
                .file = f.file,
                .function = f.function,
                .line = f.line,
                .column = f.column,
                .is_app_code = f.is_app_code,
            }) catch unreachable;
        }

        var ser_req: ?SerializedRequest = null;
        if (e.request) |req| {
            var ser_hdrs = Vapor.Array(SerializedHeader).init(frame);
            for (req.headers) |h| {
                ser_hdrs.append(.{ .key = h.key, .value = h.value }) catch unreachable;
            }
            ser_req = .{
                .method = req.method.label(),
                .url = req.url,
                .headers = ser_hdrs.items,
                .body = req.body,
                .auth_token = req.auth_token,
                .environment = req.environment,
            };
        }

        var ser_resp: ?SerializedResponse = null;
        if (e.response) |resp| {
            var ser_hdrs = Vapor.Array(SerializedHeader).init(frame);
            for (resp.headers) |h| {
                ser_hdrs.append(.{ .key = h.key, .value = h.value }) catch unreachable;
            }
            ser_resp = .{
                .status_code = resp.status_code,
                .body = resp.body,
                .headers = ser_hdrs.items,
                .elapsed_ms = resp.elapsed_ms,
            };
        }

        serialized.append(.{
            .id = e.id,
            .title = e.title,
            .message = e.message,
            .severity = e.severity.label(),
            .timestamp = e.timestamp,
            .occurrence_count = e.occurrence_count,
            .first_seen = e.first_seen,
            .last_seen = e.last_seen,
            .stack_frames = ser_frames.items,
            .request = ser_req,
            .response = ser_resp,
            .route = e.route,
            .handler = e.handler,
            .middleware = e.middleware,
            .environment = e.environment,
            .release = e.release,
            .user_id = e.user_id,
            .tags = e.tags,
            .resolved = e.resolved,
            .ignored = e.ignored,
            .assigned_to = e.assigned_to,
        }) catch unreachable;
    }

    var writer = std.Io.Writer.fixed(&buffer);
    defer writer.flush() catch unreachable;
    std.json.Stringify.value(JsonErrors{ .errors = serialized.items }, .{}, &writer) catch unreachable;
    Vapor.lib.store(STORAGE_KEY, writer.buffer[0..writer.end]);
}

// ── Demo Data ────────────────────────────────────────────────────────

fn loadDemoData() void {
    const now = std.time.milliTimestamp();

    errors.append(.{
        .id = "err-001",
        .title = "NullPointerException in UserController",
        .message = "Attempted to access .email on null User object returned from database query",
        .severity = .fatal,
        .timestamp = now - 120_000,
        .occurrence_count = 47,
        .first_seen = now - 86_400_000,
        .last_seen = now - 120_000,
        .stack_frames = &.{
            .{ .file = "src/controllers/UserController.zig", .function = "getProfile", .line = 142, .column = 28, .is_app_code = true },
            .{ .file = "src/middleware/auth.zig", .function = "authenticate", .line = 67, .column = 12, .is_app_code = true },
            .{ .file = "src/router.zig", .function = "dispatch", .line = 234, .column = 8, .is_app_code = true },
            .{ .file = "lib/vapor/server.zig", .function = "handleRequest", .line = 891, .column = 16, .is_app_code = false },
        },
        .request = .{
            .method = .GET,
            .url = "/api/v1/users/profile",
            .headers = &.{
                .{ .key = "Authorization", .value = "Bearer eyJhbGciOiJIUzI1NiIs..." },
                .{ .key = "Content-Type", .value = "application/json" },
                .{ .key = "X-Request-ID", .value = "req-abc-123" },
            },
            .body = "",
            .auth_token = "Bearer eyJhbGciOiJIUzI1NiIs...",
            .environment = "production",
        },
        .response = .{
            .status_code = 500,
            .body = "{\"error\":\"Internal Server Error\",\"message\":\"null pointer dereference\"}",
            .headers = &.{
                .{ .key = "Content-Type", .value = "application/json" },
                .{ .key = "X-Request-ID", .value = "req-abc-123" },
            },
            .elapsed_ms = 234,
        },
        .route = "GET /api/v1/users/profile",
        .handler = "UserController.getProfile",
        .middleware = "auth → rateLimit → getProfile",
        .environment = "production",
        .release = "v2.4.1",
        .user_id = "usr_8f2k3j",
        .tags = &.{ "users", "auth", "critical" },
    }) catch unreachable;

    errors.append(.{
        .id = "err-002",
        .title = "ValidationError: Invalid JSON body",
        .message = "Expected field 'amount' to be a number, got string \"fifty\"",
        .severity = .error_,
        .timestamp = now - 300_000,
        .occurrence_count = 156,
        .first_seen = now - 604_800_000,
        .last_seen = now - 300_000,
        .stack_frames = &.{
            .{ .file = "src/controllers/PaymentController.zig", .function = "createPayment", .line = 89, .column = 16, .is_app_code = true },
            .{ .file = "src/validators/payment.zig", .function = "validateBody", .line = 34, .column = 24, .is_app_code = true },
            .{ .file = "src/middleware/validate.zig", .function = "run", .line = 12, .column = 8, .is_app_code = true },
        },
        .request = .{
            .method = .POST,
            .url = "/api/v1/payments",
            .headers = &.{
                .{ .key = "Authorization", .value = "Bearer eyJhbGciOiJIUzI1NiIs..." },
                .{ .key = "Content-Type", .value = "application/json" },
            },
            .body = "{\"amount\":\"fifty\",\"currency\":\"USD\",\"recipient\":\"usr_9x8k2m\"}",
            .auth_token = "Bearer eyJhbGciOiJIUzI1NiIs...",
            .environment = "production",
        },
        .response = .{
            .status_code = 422,
            .body = "{\"error\":\"Validation Error\",\"fields\":{\"amount\":\"must be a number\"}}",
            .headers = &.{.{ .key = "Content-Type", .value = "application/json" }},
            .elapsed_ms = 12,
        },
        .route = "POST /api/v1/payments",
        .handler = "PaymentController.createPayment",
        .middleware = "auth → validate → createPayment",
        .environment = "production",
        .release = "v2.4.1",
        .tags = &.{ "payments", "validation" },
    }) catch unreachable;

    errors.append(.{
        .id = "err-003",
        .title = "ConnectionTimeout: Database pool exhausted",
        .message = "All 25 connections in use, waited 30s for available connection",
        .severity = .fatal,
        .timestamp = now - 600_000,
        .occurrence_count = 12,
        .first_seen = now - 3_600_000,
        .last_seen = now - 600_000,
        .stack_frames = &.{
            .{ .file = "src/db/pool.zig", .function = "acquire", .line = 178, .column = 20, .is_app_code = true },
            .{ .file = "src/models/Order.zig", .function = "findById", .line = 45, .column = 12, .is_app_code = true },
            .{ .file = "src/controllers/OrderController.zig", .function = "getOrder", .line = 67, .column = 8, .is_app_code = true },
        },
        .request = .{
            .method = .GET,
            .url = "/api/v1/orders/ord-445",
            .headers = &.{
                .{ .key = "Authorization", .value = "Bearer eyJhbGciOiJIUzI1NiIs..." },
            },
            .body = "",
            .auth_token = "Bearer eyJhbGciOiJIUzI1NiIs...",
            .environment = "production",
        },
        .response = .{
            .status_code = 503,
            .body = "{\"error\":\"Service Unavailable\",\"message\":\"Database connection timeout\"}",
            .headers = &.{},
            .elapsed_ms = 30042,
        },
        .route = "GET /api/v1/orders/:id",
        .handler = "OrderController.getOrder",
        .middleware = "auth → getOrder",
        .environment = "production",
        .release = "v2.4.1",
        .tags = &.{ "database", "critical", "infrastructure" },
    }) catch unreachable;

    errors.append(.{
        .id = "err-004",
        .title = "RateLimitExceeded",
        .message = "Client exceeded 100 requests/minute limit",
        .severity = .warning,
        .timestamp = now - 900_000,
        .occurrence_count = 2341,
        .first_seen = now - 2_592_000_000,
        .last_seen = now - 900_000,
        .stack_frames = &.{
            .{ .file = "src/middleware/rateLimit.zig", .function = "check", .line = 56, .column = 12, .is_app_code = true },
        },
        .request = .{
            .method = .GET,
            .url = "/api/v1/search?q=widgets&page=1",
            .headers = &.{
                .{ .key = "Authorization", .value = "Bearer eyJhbGciOiJIUzI1NiIs..." },
                .{ .key = "X-Client-ID", .value = "client_bot_scraper" },
            },
            .body = "",
            .auth_token = "Bearer eyJhbGciOiJIUzI1NiIs...",
            .environment = "production",
        },
        .response = .{
            .status_code = 429,
            .body = "{\"error\":\"Too Many Requests\",\"retry_after\":60}",
            .headers = &.{
                .{ .key = "Retry-After", .value = "60" },
            },
            .elapsed_ms = 2,
        },
        .route = "GET /api/v1/search",
        .handler = "SearchController.search",
        .middleware = "auth → rateLimit",
        .environment = "production",
        .release = "v2.4.1",
        .tags = &.{ "rate-limit", "abuse" },
    }) catch unreachable;

    errors.append(.{
        .id = "err-005",
        .title = "DeprecationWarning: v1 endpoint",
        .message = "Client still using deprecated /api/v1/legacy/users endpoint, scheduled for removal in v3.0",
        .severity = .info,
        .timestamp = now - 1_800_000,
        .occurrence_count = 89,
        .first_seen = now - 7_776_000_000,
        .last_seen = now - 1_800_000,
        .stack_frames = &.{
            .{ .file = "src/middleware/deprecation.zig", .function = "warn", .line = 23, .column = 8, .is_app_code = true },
        },
        .request = .{
            .method = .GET,
            .url = "/api/v1/legacy/users",
            .headers = &.{
                .{ .key = "Authorization", .value = "Bearer eyJhbGciOiJIUzI1NiIs..." },
            },
            .body = "",
            .auth_token = "Bearer eyJhbGciOiJIUzI1NiIs...",
            .environment = "production",
        },
        .response = .{
            .status_code = 200,
            .body = "{\"data\":[],\"deprecated\":true,\"sunset\":\"2025-06-01\"}",
            .headers = &.{
                .{ .key = "Sunset", .value = "2025-06-01" },
                .{ .key = "Deprecation", .value = "true" },
            },
            .elapsed_ms = 145,
        },
        .route = "GET /api/v1/legacy/users",
        .handler = "LegacyController.getUsers",
        .middleware = "auth → deprecation → getUsers",
        .environment = "production",
        .release = "v2.4.1",
        .tags = &.{ "deprecation", "legacy" },
        .resolved = true,
    }) catch unreachable;
}
