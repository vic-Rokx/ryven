const std = @import("std");
const Vapor = @import("vapor");
const backend = @import("../backend.zig");
const Deserializer = @import("DeSe_rializer.zig");
const SQLEditor = @import("Sqleditorpage.zig");
const ChartPanel = @import("ChartPanel.zig");
const HistoryPanel = @import("HistoryPanel.zig");

const Opaque = @import("opaque-ui");
const DynamicTable = Opaque.DynamicTable;
const DataColumn = Opaque.DataColumn;
const DynamicRow = Opaque.DynamicRow;
const Value = Opaque.Value;
const Select = Opaque.Select;

// ── State ────────────────────────────────────────────────────────────

const columns: []DataColumn = &.{};
var table_results: DynamicTable(columns, .{}) = undefined;

var new_columns: Vapor.Array(DataColumn) = undefined;
pub var rows: Vapor.Array(DynamicRow) = undefined;
var select_columns: Vapor.Array(Select([]const u8).Item) = undefined;

pub const ErrResponse = struct {
    code: []const u8,
    severity: []const u8,
    message: []const u8,
    position: ?[]const u8 = null,
    table: ?[]const u8 = null,
    schema: ?[]const u8 = null,
    constraint: ?[]const u8 = null,
    detail: ?[]const u8 = null,
};

pub var err_response: ?ErrResponse = null;

// ── Lifecycle ────────────────────────────────────────────────────────

pub fn init(allocator: std.mem.Allocator) void {
    table_results.init(&.{});
    table_results.clickable = false;
    // table_results.display_mode = .virtual;
    new_columns = Vapor.Array(DataColumn).init(allocator);
    rows = Vapor.Array(DynamicRow).init(allocator);
    select_columns = Vapor.Array(Select([]const u8).Item).init(allocator);
}

// ── Submit ───────────────────────────────────────────────────────────

const fetch = Vapor.Fetch.Request.fetch;

/// What to say in place of results, when no query was sent.
pub var notice: []const u8 = "";
pub const nothing_typed = "Type a query first.";

/// Whether the editor holds no SQL, which the backend would refuse.
pub fn nothingTyped() bool {
    return std.mem.trim(u8, SQLEditor.editor.text, " \t\r\n").len == 0;
}

pub var current_req: ?*Vapor.Fetch.Request = null;
pub fn submitSql() void {
    if (nothingTyped()) {
        current_req = null;
        notice = nothing_typed;
        return;
    }
    notice = "";
    err_response = null;
    current_req = fetch(backend.url("/sql_raw"), .{
        .method = .POST,
        .use_credentials = true,
        .body = SQLEditor.editor.text,
    });
    // current_req.?.mock = .{ .error_response = .{
    //     .code = 404,
    //     .body = "{ \"code\": \"400\", \"severity\": \"ERROR\", \"message\": \"Forced Error\" }",
    //     .message = "Forced Error",
    //     .kind = .http,
    //     .elapsed_ms = 300,
    //     .url = "http://localhost:8080/sql_raw",
    // } };
    current_req.?.handle(handleResponse, .{});
    // current_req.?.force_error = true;
    // current_req.?.forced_error_response = .{ .err = .{
    //     .code = 404,
    //     .message = "Forced Error",
    //     .body = "{ \"code\": \"400\", \"severity\": \"ERROR\", \"message\": \"Forced Error\" }",
    //     .type = "",
    //     .ok = false,
    //     .url = "",
    //     .redirected = false,
    //     .headers = null,
    //     .content_type = "",
    //     .content_length = 0,
    //     .elapsed_ms = 0,
    //     .error_kind = "",
    //     .error_name = "",
    // } };
    // current_req.?.handle(handleResponse, .{});
}

fn handleResponse(response: Vapor.Fetch.Result) void {
    switch (response) {
        .ok => |resp| handleSuccess(resp),
        .err => |resp| handleError(resp),
    }
}

fn handleError(resp: Vapor.Fetch.ErrorResponse) void {
    err_response = errorOf(resp);
    HistoryPanel.recordError(SQLEditor.editor.text, err_response.?.message);
}

/// Postgres's error, which the backend answers as JSON; else what the backend
/// said itself; else that it did not answer.
pub fn errorOf(resp: Vapor.Fetch.ErrorResponse) ErrResponse {
    if (resp.kind != .http) return .{ .code = "", .severity = "", .message = "The backend could not be reached." };
    return Vapor.Kit.Json.parse(ErrResponse, resp.body, .view) catch .{ .code = "", .severity = "", .message = Vapor.persist.dupe(resp.body) };
}

fn handleSuccess(resp: Vapor.Fetch.Response) void {
    const allocator = Vapor.lib.allocator_global;

    var result = Deserializer.QueryResult.fromJson(allocator, resp.body) catch |err| {
        std.log.err("Failed to parse result: {any} {s}", .{ err, resp.body });
        return;
    };
    defer result.deinit(allocator);

    freeResultData(allocator);

    if (result.rows.len == 0) {
        err_response = ErrResponse{
            .message = "No results found",
            .code = "200",
            .severity = "INFO",
        };
    }

    for (result.rows, 0..) |row, row_idx| {
        var dynamic_row = DynamicRow.init(allocator);

        for (row, 0..) |val, col_idx| {
            const col_name = if (row_idx == 0) blk: {
                const name = allocator.dupe(u8, result.columns[col_idx].name) catch unreachable;
                new_columns.append(.{
                    .name = name,
                    .type = result.columns[col_idx].oid.columnType(),
                }) catch unreachable;
                select_columns.append(.{ .value = name, .label = name }) catch unreachable;
                break :blk name;
            } else new_columns.items[col_idx].name;

            putTypedValue(&dynamic_row, col_name, val, allocator);
        }

        rows.append(dynamic_row) catch unreachable;
    }

    ChartPanel.resetColumns(select_columns.items);
    table_results.regenerate(new_columns.items, rows.items);
    HistoryPanel.recordSuccess(SQLEditor.editor.text, rows.items.len);
}

fn freeResultData(allocator: std.mem.Allocator) void {
    for (rows.items) |*row| {
        row.deinit();
    }
    rows.clearRetainingCapacity();

    for (new_columns.items) |col| {
        allocator.free(col.name);
    }
    new_columns.clearRetainingCapacity();
    select_columns.clearRetainingCapacity();
}

pub fn putTypedValue(dynamic_row: *DynamicRow, col_name: []const u8, val: Deserializer.Value, allocator: std.mem.Allocator) void {
    const entry: Value = switch (val) {
        .null_ => .{ .null = null },
        .bool_ => |v| .{ .boolean = v },
        .int2 => |v| .{ .int = v },
        .int4 => |v| .{ .int = v },
        .int8 => |v| .{ .int = v },
        .float4 => |v| .{ .float = v },
        .float8 => |v| .{ .float = v },
        .text, .uuid, .numeric => |v| .{ .string = allocator.dupe(u8, v) catch unreachable },
        .json => |v| .{ .json = allocator.dupe(u8, v) catch unreachable },
        .timestamp => |v| if (Vapor.DateTime.fromTimestamp(v)) |datetime|
            .{ .datetime = datetime }
        else |_|
            .{ .string = std.fmt.allocPrint(allocator, "{d}", .{v}) catch unreachable },
        .interval => |v| blk: {
            var buf: [128]u8 = undefined;
            break :blk .{ .string = allocator.dupe(u8, v.toPgText(&buf)) catch unreachable };
        },
        .bytea => |v| .{ .string = std.fmt.allocPrint(allocator, "\\x{x}", .{v}) catch unreachable },
        .unknown => |v| .{ .string = std.fmt.allocPrint(allocator, "<{d} bytes of type {d}>", .{ v.data.len, v.oid }) catch unreachable },
    };
    dynamic_row.put(col_name, entry) catch unreachable;
}

// ── Download ───────────────────────────────────────────────────────────

pub fn downloadJson() void {
    table_results.download(.json);
}

// ── Render ───────────────────────────────────────────────────────────
pub fn renderTable() void {
    table_results.render();
}
