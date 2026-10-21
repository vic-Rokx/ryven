// ============================================================================
// table_view.zig — Dynamic data table page with search, detail sheet, and
//                  remote SQL fetching via Vapor UI framework.
//
// Overview:
//   This module renders a paginated, searchable table whose columns and rows
//   are populated at runtime from a SQL query response. Clicking a row opens
//   a slide-over sheet displaying that row's fields. Results can also be
//   downloaded as JSON.
//
// Key concepts:
//   - DynamicTable / DynamicRow: runtime-defined table (columns not known at
//     compile time).
//   - Sheet: a slide-over panel that shows detail for the selected row.
//   - Vapor.Kit.Fetch: HTTP client used to POST raw SQL and parse results.
//   - Select / Field / PopOver: reusable Opaque UI components.
//
// User actions (inside the detail sheet):
//   - Delete: removes the user row from `users` (with confirmation).
//   - Ban:    copies the user into `banned_users`, then deletes from `users`
//             (with confirmation). Wrapped in a transaction for atomicity.
// ============================================================================

const std = @import("std");
const Vapor = @import("vapor");
const backend = @import("../backend.zig");

// ── Vapor UI primitives ────────────────────────────────────────────────
const Text = Vapor.Text;
const Box = Vapor.Box;
const Stack = Vapor.Stack;
const Icon = Vapor.Icon;
const TextFmt = Vapor.TextFmt;
const Number = Vapor.Number;
const ButtonCtx = Vapor.Button;

// ── Theme ──────────────────────────────────────────────────────────────
const toggleTheme = @import("theme").toggleTheme;

// ── Shared / Opaque components ─────────────────────────────────────────
const Opaque = @import("opaque-ui");
const Field = Opaque.Field;
const Sheet = Opaque.Sheet;
const Select = Opaque.Select;
const PopOver = Opaque.PopOver;
const DynamicTable = Opaque.DynamicTable;
const DynamicRow = Opaque.DynamicRow;
const DataColumn = Opaque.DataColumn;
const Value = Opaque.Value;

// ── Deserializer (SQL result parsing) ──────────────────────────────────
const Deserializer = @import("../acorn/DeSe_rializer.zig");

const ResultStore = @import("../acorn/ResultStore.zig");

// ============================================================================
// MODULE STATE
// ============================================================================

/// Column definitions — starts empty; populated after first fetch.
const columns: []DataColumn = &.{};

/// The runtime-generated table widget.
var table: DynamicTable(columns, .{}) = undefined;

/// Currently inspected value / row (set on click, read by the sheet).
var current_value: *Value = undefined;
var current_row: *DynamicRow = undefined;

/// Search state.
var search_query: []const u8 = "";
var selected_column: usize = 0;

/// Column selector for search filtering.
var select_columns: Vapor.Array(Select([]const u8).Item) = undefined;

/// Slide-over detail sheet.
var sheet: Sheet = .{ .content = showRowDetails, .on_close = onSheetClose };

/// Dynamic data arrays — rebuilt on every successful fetch.
var new_columns: Vapor.Array(DataColumn) = undefined;
var rows: Vapor.Array(DynamicRow) = undefined;

/// Most recent error response (displayed in UI when non-null).
pub var err_response: ?ErrResponse = null;

/// True while an HTTP request is in flight.
var requesting: bool = false;

// ── Confirmation dialog state ──────────────────────────────────────────

/// Which destructive action the user is about to confirm.
const ConfirmAction = enum { none, delete, ban };
var pending_action: ConfirmAction = .none;

/// Feedback message shown briefly after an action succeeds or fails.
var action_feedback: ?ActionFeedback = null;

const ActionFeedback = struct {
    message: []const u8,
    is_error: bool,
};

// ============================================================================
// DATA TYPES
// ============================================================================

/// Structured error returned by the SQL backend.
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

// ── Types ────────────────────────────────────────────────────────────

const Column = struct {
    name: []const u8,
    type: []const u8,
    value: i64 = 0,
};

const Schema = struct {
    toggle: bool = false,
    rows: Vapor.Array(Column),
};

const SchemaDetails = struct {
    rows: Vapor.Array(Column),
};

// ── State ────────────────────────────────────────────────────────────

pub var schemas: ?std.StringHashMap(Schema) = null;
pub var schema_details: ?std.StringHashMap(SchemaDetails) = null;

// ============================================================================
// INITIALIZATION
// ============================================================================

pub fn init() void {
    Vapor.Page(.{ .src = @src() }, render, null);

    const allocator = Vapor.arena(.persist);

    schemas = std.StringHashMap(Schema).init(allocator);
    schema_details = std.StringHashMap(SchemaDetails).init(allocator);

    // Table setup
    table.init(&.{});
    table.per_page = 16;
    table.on_item_click = onItemClick;
    table.on_row_click = onRowClick;
    table.click_on_row = true;

    // Dynamic arrays
    new_columns = Vapor.Array(DataColumn).init(allocator);
    rows = Vapor.Array(DynamicRow).init(allocator);
    select_columns = Vapor.Array(Select([]const u8).Item).init(allocator);
}

// ============================================================================
// DATA FETCHING
// ============================================================================

const fetch = Vapor.fetch;

pub fn fetchSchemas() void {
    Vapor.fetch(backend.url("/sql_schemas"), .{
        .method = .GET,
        .use_credentials = true,
    }).handle(handleResponse, .{});
}

fn handleResponse(response: Vapor.Fetch.Result) void {
    switch (response) {
        .ok => |resp| handleSuccess(resp),
        .err => |resp| std.log.err("Failed to fetch schemas: {s} {s} {s}", .{ @tagName(resp.kind), resp.message, resp.body }),
    }
}

fn handleSuccess(resp: Vapor.Fetch.Response) void {
    var sc = schemas orelse return;
    const allocator = Vapor.arena(.persist);

    var result = Deserializer.QueryResult.fromJson(allocator, resp.body) catch |err| {
        std.log.err("Failed to parse result: {any} {s}", .{ err, resp.body });
        return;
    };
    defer result.deinit(allocator);

    var schema: *Schema = undefined;
    for (result.rows) |row| {
        for (row, 0..) |val, col_idx| {
            const col_name = result.columns[col_idx].name;
            if (std.mem.eql(u8, col_name, "table_name")) {
                schema = sc.getPtr(val.text) orelse blk: {
                    sc.put(
                        Vapor.dupe(val.text, .persist),
                        Schema{ .rows = Vapor.Array(Column).init(allocator) },
                    ) catch unreachable;
                    break :blk sc.getPtr(val.text) orelse unreachable;
                };
                continue;
            }
            if (std.mem.eql(u8, col_name, "column_name")) {
                schema.rows.append(.{
                    .name = Vapor.dupe(val.text, .persist),
                    .type = "",
                }) catch unreachable;
            }
            if (std.mem.eql(u8, col_name, "data_type")) {
                schema.rows.items[schema.rows.items.len - 1].type = Vapor.dupe(val.text, .persist);
            }
        }
    }
    schemas = sc;

    // Free previous result data before populating new data.
    freeResultData(allocator);

    if (result.rows.len == 0) {
        err_response = .{
            .message = "No results found",
            .code = "200",
            .severity = "INFO",
        };
        return;
    }

    for (result.rows, 0..) |row, row_idx| {
        var dynamic_row = DynamicRow.init(allocator);

        for (row, 0..) |val, col_idx| {
            // On the first row, register column metadata.
            const col_name = if (row_idx == 0) blk: {
                const name = allocator.dupe(u8, result.columns[col_idx].name) catch unreachable;
                new_columns.append(.{
                    .name = name,
                    .type = result.columns[col_idx].oid.columnType(),
                }) catch unreachable;
                select_columns.append(.{ .value = name, .label = name }) catch unreachable;
                break :blk name;
            } else new_columns.items[col_idx].name;

            ResultStore.putTypedValue(&dynamic_row, col_name, val, allocator);
        }

        rows.append(dynamic_row) catch unreachable;
    }

    table.regenerate(new_columns.items, rows.items);
}

pub fn fetchScehmasDetails() void {
    Vapor.fetch(backend.url("/dashboard/overview"), .{
        .method = .GET,
        .use_credentials = true,
    }).handle(handleDetailsResponse, .{});
}

fn handleDetailsResponse(response: Vapor.Fetch.Result) void {
    switch (response) {
        .ok => |resp| handleDetailsSuccess(resp),
        .err => |resp| std.log.err("Failjd to Detailed Schemas schemas: {s} {s}", .{ @tagName(resp.kind), resp.message }),
    }
}

fn handleDetailsSuccess(resp: Vapor.Fetch.Response) void {
    var sc_details = schema_details orelse return;
    const allocator = Vapor.arena(.persist);

    var result = Deserializer.QueryResult.fromJson(allocator, resp.body) catch |err| {
        std.log.err("Failed to parse result: {any} {s}", .{ err, resp.body });
        return;
    };
    defer result.deinit(allocator);

    var schema: *SchemaDetails = undefined;
    for (result.rows) |row| {
        for (row, 0..) |val, col_idx| {
            const col_name = result.columns[col_idx].name;
            if (std.mem.eql(u8, col_name, "table_name")) {
                schema = sc_details.getPtr(val.text) orelse blk: {
                    sc_details.put(
                        Vapor.dupe(val.text, .persist),
                        SchemaDetails{ .rows = Vapor.Array(Column).init(allocator) },
                    ) catch unreachable;
                    break :blk sc_details.getPtr(val.text) orelse unreachable;
                };
                continue;
            }
            if (std.mem.eql(u8, col_name, "estimated_row_count") or std.mem.eql(u8, col_name, "total_size") or std.mem.eql(u8, col_name, "index_size") or std.mem.eql(u8, col_name, "table_size") or std.mem.eql(u8, col_name, "column_count")) {
                schema.rows.append(.{
                    .name = Vapor.dupe(col_name, .persist),
                    .type = "bigint",
                    .value = val.int8,
                }) catch unreachable;
            }
        }
    }
    schema_details = sc_details;
}

// ============================================================================
// EVENT HANDLERS
// ============================================================================

/// Called when a table row is clicked — opens the detail sheet.
var content: []const u8 = "";
fn onRowClick(row: *DynamicRow) void {
    const raw_json = DynamicTable(&.{}, .{}).hashMapsToJson(Vapor.arena(.persist), &.{row.*}) catch "";
    content = Vapor.utils.formatJson(raw_json);

    std.log.info("onRowClick {s}", .{content});
    current_row = row;

    // Reset action state when opening a new row.
    pending_action = .none;
    action_feedback = null;

    sheet.open();
}

fn onSheetClose(_: *Sheet) void {
    Vapor.arena(.persist).free(content);
    content = "";
    pending_action = .none;
    action_feedback = null;
}

/// Called when an individual cell value is clicked.
fn onItemClick(value: *Value) void {
    std.log.info("onItemClick {any}", .{value});
}

/// Search input handler — delegates to the table's built-in search.
fn onSearch(evt: *Vapor.Event) void {
    table.onSearch(evt.text(), selected_column);
}

/// Column-selector handler — maps the selected label back to a column index.
fn onSelect(_: *Select([]const u8), item: *Select([]const u8).Item) void {
    for (columns, 0..) |column, i| {
        if (std.mem.eql(u8, column.name, item.value)) {
            selected_column = i;
        }
    }
}

/// Copies text to the system clipboard (used in the detail sheet).
fn copyToClipboard(email: []const u8) void {
    std.log.info("copy {s}", .{email});
    Vapor.Clipboard.copy(email);
}

// ============================================================================
// USER ACTIONS — Delete & Ban
// ============================================================================

/// Returns the current row's `id` value as a string, or null if unavailable.
fn getCurrentUserId() ?[]const u8 {
    if (current_row.get("id")) |value| {
        return switch (value) {
            .string => |v| v,
            else => null,
        };
    }
    return null;
}

/// Returns the current row's `email` value as a string (for display in
/// confirmation dialogs), or a fallback.
fn getCurrentUserEmail() []const u8 {
    if (current_row.get("email")) |value| {
        return switch (value) {
            .string => |v| v orelse "unknown",
            else => "unknown",
        };
    }
    return "unknown";
}

// ── Delete ──────────────────────────────────────────────────────────────

/// Step 1: User clicks "Delete" → show confirmation.
fn onDeleteClicked() void {
    pending_action = .delete;
    action_feedback = null;
}

/// Step 2: User confirms deletion → execute SQL.
/// SQL: DELETE FROM users WHERE id = '<uuid>'
fn onConfirmDelete() void {
    const user_id = getCurrentUserId() orelse {
        action_feedback = .{ .message = "Cannot delete: user ID not found", .is_error = true };
        pending_action = .none;
        return;
    };

    requesting = true;
    const sql = std.fmt.allocPrint(
        Vapor.arena(.frame),
        "DELETE FROM users WHERE id = '{s}'",
        .{user_id},
    ) catch unreachable;

    fetch(backend.url("/sql_raw"), .{
        .method = .POST,
        .use_credentials = true,
        .body = sql,
    }).handle(handleActionResponse, .{});

    pending_action = .none;
}

// ── Ban ─────────────────────────────────────────────────────────────────

/// Step 1: User clicks "Ban" → show confirmation.
fn onBanClicked() void {
    pending_action = .ban;
    action_feedback = null;
}

/// Step 2: User confirms ban → copy user to `banned_users`, then delete
/// from `users`. Both statements are wrapped in a transaction.
/// SQL:
///   BEGIN;
///   INSERT INTO banned_users SELECT * FROM users WHERE id = '<uuid>';
///   DELETE FROM users WHERE id = '<uuid>';
///   COMMIT;
fn onConfirmBan() void {
    const user_id = getCurrentUserId() orelse {
        action_feedback = .{ .message = "Cannot ban: user ID not found", .is_error = true };
        pending_action = .none;
        return;
    };

    requesting = true;
    const sql = std.fmt.allocPrint(
        Vapor.arena(.frame),
        "BEGIN; " ++
            "INSERT INTO banned_users SELECT * FROM users WHERE id = '{s}'; " ++
            "DELETE FROM users WHERE id = '{s}'; " ++
            "COMMIT;",
        .{ user_id, user_id },
    ) catch unreachable;

    fetch(backend.url("/sql_raw"), .{
        .method = .POST,
        .use_credentials = true,
        .body = sql,
    }).handle(handleActionResponse, .{});

    pending_action = .none;
}

// ── Shared cancel / response handlers ───────────────────────────────────

/// Cancel the pending confirmation dialog.
fn onCancelAction() void {
    pending_action = .none;
}

/// Handles the response for both delete and ban actions.
/// On success: closes the sheet and re-fetches the user list.
/// On failure: displays an error message inside the sheet.
fn handleActionResponse(response: Vapor.Fetch.Result) void {
    requesting = false;
    switch (response) {
        .ok => {
            action_feedback = .{ .message = "Action completed successfully", .is_error = false };
            sheet.close();
        },
        .err => |resp| {
            const parsed = Vapor.Kit.Json.parse(ErrResponse, resp.body, .view) catch {
                action_feedback = .{ .message = "Request failed", .is_error = true };
                return;
            };
            action_feedback = .{ .message = parsed.message, .is_error = true };
        },
    }
}

// ============================================================================
// MEMORY MANAGEMENT
// ============================================================================

/// Releases all row / column data from the previous fetch so we can repopulate.
fn freeResultData(allocator: std.mem.Allocator) void {
    for (rows.items) |*row| row.deinit();
    rows.clearRetainingCapacity();

    for (new_columns.items) |col| allocator.free(col.name);
    new_columns.clearRetainingCapacity();
    select_columns.clearRetainingCapacity();
}

// ============================================================================
// VALUE CONVERSION
// ============================================================================

// ============================================================================
// DOWNLOAD
// ============================================================================

pub fn downloadJson() void {
    table.download(.json);
}

// ============================================================================
// UI COMPONENTS
// ============================================================================

/// Renders the search input field with a focus-aware border.
fn FieldComp(field: *Field) Vapor.Builder(.pure) {
    return Stack()
        .width(.percent(100))
        .spacing(8)
        .pos(.relative)
        .height(.px(32))
        .border(.sharp(.all(1), if (field.is_focused) .palette(.tint) else .palette(.border_color_light)))
        .background(field.background);
}

// ============================================================================
// DETAIL SHEET — renders all fields for the selected row
// ============================================================================

pub fn BracketComponent(_: *Opaque.Tabs, name: []const u8, is_active: bool) void {
    Vapor.TextFmt("[{s}]", .{Vapor.utils.toLowerCase(name, .frame)})
        .pointer()
        .fontFamily("IBM Plex Sans,monospace")
        .font(16, 300, if (is_active) .palette(.text_color) else .palette(.text_secondary))
        .end();
}

fn showRowDetails(_: *Sheet) void {
    Stack()
        .width(.percent(100))
        .height(.percent(100))
        .layout(.top_left)
        .children({
        var index: usize = 0;

        // ── Tab bar ────────────────────────────────────────────────
        Box()
            .width(.percent(100))
            .mb(8)
            .children({
            index = Opaque.Tabs.create("detail-tabs", &.{ "Overview", "JSON" })
                .Trigger(BracketComponent);
        });

        switch (index) {
            // ── Overview tab ───────────────────────────────────────
            0 => {
                renderEmailHeader();

                for (new_columns.items) |col| {
                    renderDetailField(col);
                }

                // Action feedback banner (success / error)
                renderActionFeedback();

                // Confirmation dialog or action buttons (Delete / Ban)
                renderActionSection();
            },
            // ── JSON tab ───────────────────────────────────────────
            1 => {
                Box()
                    .width(.percent(100))
                    .padding(.all(12))
                    .background(.palette(.text_color))
                    .children({
                    Text(content)
                        .fontFamily("JetBrains Mono,monospace")
                        .whiteSpace(.pre)
                        .font(14, 300, .palette(.background)).end();
                });
            },
            else => {},
        }
    });
}

// ============================================================================
// SHEET ACTION SECTION — Delete / Ban buttons + confirmation dialogs
// ============================================================================

/// Renders the action buttons (Delete / Ban) or a confirmation dialog
/// depending on `pending_action` state.
fn renderActionSection() void {
    Stack()
        .width(.percent(100))
        .height(.expand)
        .layout(.bottom_left)
        .mb(16)
        .padding(.xy(8, 0))
        .spacing(16)
        .children({
        Text("Danger Zone")
            .font(18, 300, .palette(.text_color))
            .end();
        switch (pending_action) {
            // ── No pending action → show Delete & Ban buttons ──────
            .none => {
                Box()
                    .width(.percent(100))
                    .spacing(8)
                    .layout(.left_center)
                    .children({

                    // Delete button (red)
                    ButtonCtx(onDeleteClicked, .{})
                        .height(.px(36))
                        .padding(.xy(16, 0))
                        .layout(.center)
                        .pointer()
                        .children({
                        Box().spacing(6).layout(.left_center).children({
                            Icon(.trash)
                                .end();
                            Text("Delete User")
                                .font(14, 100, .palette(.text_color))
                                .end();
                        });
                    });

                    // Ban button (amber)
                    ButtonCtx(onBanClicked, .{})
                        .height(.px(36))
                        .padding(.xy(16, 0))
                        .layout(.center)
                        .pointer()
                        .children({
                        Box().spacing(6).layout(.left_center).children({
                            // Icon(.shield_off)
                            //     .font(14, 300, .white)
                            //     .end();
                            Text("Ban User")
                                .font(14, 100, .palette(.text_color))
                                .end();
                        });
                    });
                });
            },

            // ── Confirm delete ─────────────────────────────────────
            .delete => {
                renderConfirmDialog(
                    "Delete User",
                    "Are you sure you want to permanently delete this user? This action cannot be undone.",
                    onConfirmDelete,
                );
            },

            // ── Confirm ban ────────────────────────────────────────
            .ban => {
                renderConfirmDialog(
                    "Ban User",
                    "This will move the user to banned_users and remove them from the active users table.",
                    onConfirmBan,
                );
            },
        }
    });
}

/// Reusable confirmation dialog: title, warning message, confirm + cancel
/// buttons. `confirm_color` tints the confirm button, `on_confirm` is called
/// when the user clicks "Confirm".
fn renderConfirmDialog(
    title: []const u8,
    message: []const u8,
    on_confirm: anytype,
) void {
    Stack()
        .width(.percent(100))
        .spacing(12)
        .padding(.all(16))
        .border(.sharp(.all(1), .palette(.border_color_light)))
        .radius(.all(6))
        .background(.palette(.background))
        .children({

        // Title
        Text(title)
            .font(16, 600, .palette(.text_color))
            .end();

        // Email of the affected user for context
        TextFmt("User: {s}", .{getCurrentUserEmail()})
            .font(14, 300, .palette(.text_secondary))
            .end();

        // Warning message
        Text(message)
            .font(14, 300, .palette(.text_color))
            .end();

        // Confirm / Cancel buttons
        Box()
            .width(.percent(100))
            .spacing(8)
            .layout(.left_center)
            .mt(4)
            .children({

            // Confirm (colored)
            ButtonCtx(on_confirm, .{})
                .height(.px(34))
                .padding(.xy(16, 0))
                .layout(.center)
                .radius(.all(4))
                .pointer()
                .children({
                Text("Confirm")
                    .font(14, 500, .white)
                    .end();
            });

            // Cancel (outlined)
            ButtonCtx(onCancelAction, .{})
                .height(.px(34))
                .padding(.xy(16, 0))
                .layout(.center)
                .border(.sharp(.all(1), .palette(.border_color_light)))
                .background(.transparent)
                .radius(.all(4))
                .pointer()
                .children({
                Text("Cancel")
                    .font(14, 500, .palette(.text_color))
                    .end();
            });
        });
    });
}

/// Renders a transient success/error banner if `action_feedback` is set.
fn renderActionFeedback() void {
    if (action_feedback) |fb| {
        Box()
            .width(.percent(100))
            .mt(8)
            .padding(.xy(12, 8))
            .radius(.all(4))
            .background(if (fb.is_error) .hex("#FEE2E2") else .hex("#D1FAE5"))
            .children({
            Text(fb.message)
                .font(14, 400, if (fb.is_error) .hex("#DC2626") else .hex("#059669"))
                .end();
        });
    }
}

/// Renders the email field at the top of the detail sheet with a copy button.
fn renderEmailHeader() void {
    if (current_row.get("email")) |value| {
        switch (value) {
            .string => |v| {
                Box().width(.percent(100)).spacing(8)
                    .border(.thin(.palette(.border_color_light)))
                    .radius(.all(4))
                    .mb(8)
                    .padding(.xy(12, 8))
                    .layout(.x_between_center)
                    .items(.{
                    Text(v.?).font(18, 300, .palette(.text_color)),
                    ButtonCtx(copyToClipboard, .{v.?})
                        .width(.px(32))
                        .height(.px(32))
                        .layout(.center)
                        .background(.transparent)
                        .pointer()
                        .children({
                        Icon(.copy)
                            .font(14, 300, .palette(.text_color))
                            .end();
                    }),
                });
            },
            else => {},
        }
    }
}

/// Renders a single column's value inside the detail sheet.
fn renderDetailField(col: DataColumn) void {
    if (current_row.get(col.name)) |value| {
        Box()
            .width(.percent(100))
            .border(.bottom(1, .palette(.border_color_light)))
            .padding(.xy(8, 12))
            .spacing(8)
            .children({
            Text(col.name).font(14, 300, .palette(.text_color)).end();
            renderValue(value);
        });
    }
}

/// Renders a `Value` as text. Handles all supported types uniformly:
/// floats, ints, strings, datetimes, and booleans. Null optionals
/// display "Empty".
fn renderValue(value: Value) void {
    switch (value) {
        .float => |v| renderOptional(v, .number),
        .int => |v| renderOptional(v, .number),
        .string => |v| {
            if (v) |s| {
                Text(s).ellipsis(.dot).fontSize(14).end();
            } else {
                renderEmpty();
            }
        },
        .datetime => |v| {
            if (v) |dt| {
                Text(dt.format(Vapor.arena(.frame)) catch "Error Formatting")
                    .fontSize(14)
                    .ellipsis(.dot)
                    .end();
            } else {
                renderEmpty();
            }
        },
        .boolean => |v| {
            if (v) |b| {
                Text(if (b) "true" else "false")
                    .fontSize(14)
                    .ellipsis(.dot).end();
            } else {
                renderEmpty();
            }
        },
        else => {},
    }
}

/// Display mode for `renderOptional`.
const DisplayKind = enum { number, text };

/// Generic helper: renders a value or "Empty" when the optional is null.
fn renderOptional(v_op: anytype, kind: DisplayKind) void {
    if (v_op) |v| {
        switch (kind) {
            .number => Number(v).ellipsis(.dot).fontSize(14).end(),
            .text => {},
            // .text => Text(v).ellipsis(.dot).fontSize(14).end(),
        }
    } else {
        renderEmpty();
    }
}

/// Renders the "Empty" placeholder text.
fn renderEmpty() void {
    Text("Empty").ellipsis(.dot).fontSize(14).end();
}

// ============================================================================
// TABLE RENDER HELPER
// ============================================================================

pub fn renderTable() void {}

// ============================================================================
// PAGE LIFECYCLE
// ============================================================================

/// Mount hook — triggers the initial data fetch when the page loads.
fn mount() void {
    fetchSchemas();
}

// ============================================================================
// MAIN RENDER — page entry point
// ============================================================================

pub fn render() void {
    Stack()
        .onMount(mount, .{})
        .width(.percent(100))
        .padding(.all(28))
        .scroll(.none())
        .spacing(8)
        .children({

        // // ── Search bar ─────────────────────────────────────────────
        Box()
            .width(.percent(50))
            .layout(.left_center)
            .spacing(8)
            .children({
            Box()
                .width(.percent(50))
                .layout(.left_center)
                .children({
                Field.create(.{
                    .label = "Search...",
                    .value = .{ .string = &search_query },
                    .on_change = onSearch,
                }).Component(FieldComp);
            });
        });

        // ── Error banner or data table ─────────────────────────────
        if (err_response) |err| {
            Stack()
                .spacing(8)
                .width(.percent(30))
                .border(.thin(.palette(.text_color)))
                .padding(.all(8))
                .children({
                TextFmt("{s} {s}", .{ err.code, err.severity })
                    .font(16, 300, .palette(.text_color))
                    .end();
                Text(err.message)
                    .font(14, 300, .palette(.text_color))
                    .end();
            });
        } else {
            table.render();
        }
    });

    // Lifecycle hooks & overlays
    sheet.render();
}
