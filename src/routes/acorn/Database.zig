const std = @import("std");
const Vapor = @import("vapor");
const backend = @import("../backend.zig");
const Text = Vapor.Text;
const Row = Vapor.Row;
const Stack = Vapor.Stack;
const Center = Vapor.Center;
const Icon = Vapor.Icon;
const Label = Vapor.Label;
const TextFmt = Vapor.TextFmt;
const TextField = Vapor.TextField;
const TextArea = Vapor.TextArea;
const Animation = Vapor.Animation;
const toggleTheme = @import("theme").toggleTheme;
const Shell = @import("Shell.zig");
const Theme = Shell.Theme;
const Opaque = @import("opaque-ui");
const Field = Opaque.Field;
const Tooltip = Opaque.Tooltip;
const Button = Opaque.Button;
const Chart = Opaque.Chart;
const Tabs = Opaque.Tabs;
const Table = Opaque.Table;
const Column = Opaque.Column;
const Action = Opaque.Action;
const DynamicTable = Opaque.DynamicTable;
const DynamicRow = Opaque.DynamicRow;
const PopOver = Opaque.PopOver;
const DataColumn = Opaque.DataColumn;
const ColumnType = Opaque.ColumnType;
const Value = Opaque.Value;
const Toast = Opaque.Toast;
// const RyvenButton = @import("../../components/RyvenButton.zig").Button;
// const Wrap = @import("../../components/RyvenButton.zig").Wrap;
const Deserializer = @import("../acorn/DeSe_rializer.zig");
const SqlInsert = @import("sql_insert.zig"); // adjust path to wherever you put it
const ResultStore = @import("ResultStore.zig");
const JsonEditor = @import("../ryven/JsonEditor.zig");

const Select = Opaque.Select;
const Sheet = Opaque.Sheet;
const Switch = Opaque.Switch;
const DatePicker = Opaque.DatePicker;
const StringSelect = Opaque.StringSelect;

// ============================================================================
// DATA TYPES
// ============================================================================

// ============================================================================
// INITIALIZATION
// ============================================================================

const columns: []const DataColumn = &.{};
var table: DynamicTable(columns, .{}) = undefined;
var search_query: []const u8 = "";
var query: []const u8 = "";
var search_select_columns: StringSelect = undefined;
var new_columns: Vapor.Array(DataColumn) = undefined;
var rows: Vapor.Array(DynamicRow) = undefined;
var sheet: Sheet = .{ .content = AddRowEditor, .size = 512 };
var column_editor: Sheet = .{ .content = ColumnEditor, .size = 512 };
var date_picker: DatePicker = undefined;
/// Empty until the schema arrives, when there are no tables.
var current_table_name: []const u8 = "";

var filter_columns: Select([]const u8) = undefined;

var popover: PopOver = .{ .trigger = "Popover" };

const InsertType = enum { row, column };

const Insert = struct {
    title: []const u8,
    description: []const u8,
    icon: Vapor.IconTokens,
    type: InsertType,
};

var insert_columns: Select(Insert) = undefined;

var select_columns: Vapor.Array([]const u8) = undefined;

var select_table: Opaque.StringSelect = undefined;

pub const ColumnValue = union(enum) {
    field: Field.Value,
    json: *JsonEditor,
    interval: *Opaque.Interval,
    empty: void,
};

var values: Vapor.Array(ColumnValue) = undefined;

/// Local arena for AddRowEditor state (values, json editors, etc.).
/// Cleared every time the editor is opened so we don't leak across uses.
var editor_arena: std.heap.ArenaAllocator = undefined;

const SchemaColumn = struct {
    name: []const u8,
    type: []const u8 = "",
    value: i64 = 0,
    default: []const u8 = "",
    is_primary_key: bool = false,
    fn color(self: SchemaColumn) Vapor.Types.Color {
        const eql = std.mem.eql;
        if (eql(u8, self.type, "integer") or eql(u8, self.type, "bigint")) return .hex("#E20CB0");
        if (eql(u8, self.type, "text")) return .hex("#91B44E");
        if (eql(u8, self.type, "boolean")) return .palette(.tint);
        if (eql(u8, self.type, "json") or eql(u8, self.type, "jsonb")) return .hex("#F45128");
        if (std.ascii.startsWithIgnoreCase(self.type, "timestamp")) return .hex("#23DFB3");
        return .palette(.text_color);
    }
};

const Schema = struct {
    toggle: bool = false,
    rows: Vapor.Array(SchemaColumn),
};

pub var schemas: ?std.StringHashMap(Schema) = null;

pub fn init() void {
    Vapor.Page(.{ .route = "/database" }, render, null);

    editor_arena = std.heap.ArenaAllocator.init(Vapor.arena(.persist));

    current_table_name = Vapor.lib.getStore([]const u8, "ryven.current_selected_table") orelse "";
    std.log.info("current_table_name: {s}", .{current_table_name});

    search_select_columns = .init("Select Column", &.{});

    search_select_columns.border = .sharp(.all(1), .palette(.border_color_light));
    search_select_columns.selected_border = .sharp(.all(1), .palette(.tint));
    search_select_columns.shadow = null;
    search_select_columns.height = .px(32);

    search_select_columns.on_select = onSelect;
    search_select_columns.trigger = "Column...";

    insert_columns = .fromItems(&.{
        .{ .value = Insert{ .title = "Insert Row", .description = "Insert a new row", .icon = .view_stacked, .type = .row }, .label = "Insert" },
        .{ .value = Insert{ .title = "Insert Column", .description = "Delete a row", .icon = .view_stacked, .type = .column }, .label = "Delete" },
    });

    insert_columns.height = .px(32);

    insert_columns.border = .sharp(.all(1), .palette(.border_color_light));
    insert_columns.selected_border = .sharp(.all(1), .palette(.tint));
    insert_columns.shadow = null;

    const allocator = Vapor.arena(.persist);

    // Table setup
    table.init(&.{});
    table.per_page = 16;
    table.on_edit_column = onEditColumn;
    table.on_select = onSelectRow;
    // table.display_mode = .virtual;

    // Dynamic arrays
    new_columns = Vapor.Array(DataColumn).init(allocator);
    rows = Vapor.Array(DynamicRow).init(allocator);
    select_columns = Vapor.Array([]const u8).init(allocator);

    select_table = Opaque.StringSelect.init("Select Table", &.{});
    select_table.border = .sharp(.all(1), .palette(.border_color_light));
    select_table.selected_border = .sharp(.all(1), .palette(.tint));
    select_table.shadow = null;
    select_table.height = .px(32);
    select_table.on_select = onSelectTable;

    // values array itself uses the editor arena — it gets reset on each open
    values = Vapor.Array(ColumnValue).init(editor_arena.allocator());

    json_editor = JsonEditor.init();

    date_picker.init();

    // Inside init(), after insert_columns setup:
    const type_items = blk: {
        const fields = @typeInfo(ColumnType).@"enum".fields;
        const items = Vapor.arena(.persist).alloc(Select(ColumnType).Item, fields.len) catch unreachable;
        inline for (fields, 0..) |f, i| {
            items[i] = .{
                .value = @field(ColumnType, f.name),
                .label = f.name,
            };
        }
        break :blk items;
    };
    column_type_select = .fromItems(type_items);
    column_type_select.height = .px(32);
    column_type_select.border = .sharp(.all(1), .palette(.border_color_light));
    column_type_select.selected_border = .sharp(.all(1), .palette(.tint));
    column_type_select.shadow = null;
    column_type_select.on_select = onSelectColumnType;

    schemas = std.StringHashMap(Schema).init(allocator);
}

fn onSelectColumnType(_: *Select(ColumnType), item: *Select(ColumnType).Item) void {
    column_edit_type = item.value;
}

fn togglePrimary() void {
    column_edit_primary = !column_edit_primary;
}

fn toggleNullable() void {
    column_edit_nullable = !column_edit_nullable;
}

fn toggleIsUnique() void {
    column_edit_is_unique = !column_edit_is_unique;
}

var selected_row: ?*DynamicRow = null;
var show_row_options: bool = false;
fn onSelectRow(row: *DynamicRow) void {
    selected_row = row;
    show_row_options = true;
    if (table.selection_mode == .none) {
        show_row_options = false;
    }
    // std.log.info("Selected row with data: {any}", .{row.get(key: []const u8)});
}

fn deleteRow() void {
    if (selected_row) |row| {
        const value = row.get("id") orelse {
            std.log.err("deleteRow: selected row has no 'id' column", .{});
            return;
        };
        if (table.delete(value.toString())) {
            Toast.success(.{ .title = "Row deleted", .description = "The row was deleted successfully." });
            return;
        }
        Toast.err(.{ .title = "Delete failed", .description = "Failed to delete the row." });
    }
}

var editing_column_index: ?usize = null;

// Scratch state for ColumnEditor — written into new_columns[editing_column_index] on submit
var column_edit_name: []const u8 = "";
var column_edit_type: ColumnType = .string;
var column_edit_primary: bool = false;
var column_edit_nullable: bool = false;
var column_edit_is_unique: bool = false;

// For the type dropdown
var column_type_select: Select(ColumnType) = undefined;
fn onEditColumn(column: DataColumn) void {

    // Find the column's index in new_columns
    for (new_columns.items, 0..) |c, i| {
        if (std.mem.eql(u8, c.name, column.name)) {
            editing_column_index = i;
            break;
        }
    } else {
        std.log.err("onEditColumn: column {s} not found", .{column.name});
        return;
    }

    // Reset the editor arena and seed scratch values from the column
    _ = editor_arena.reset(.retain_capacity);
    const alloc = editor_arena.allocator();

    column_edit_name = alloc.dupe(u8, column.name) catch unreachable;
    column_edit_type = column.type;
    column_edit_primary = column.primary;
    column_edit_nullable = column.search;
    column_edit_is_unique = column.filter;
    column_type_select.default(.{ .label = @tagName(column.type), .value = column.type });

    column_editor.open();
}

var selected_schema: ?Schema = null;
fn onSelectInsert(item: *Select(Insert).Item) void {
    const sc = schemas orelse {
        std.log.err("onSelectInsert: schemas not loaded", .{});
        return;
    };
    // Reset the editor arena — frees all previous values, json editors, etc.
    _ = editor_arena.reset(.retain_capacity);
    const alloc = editor_arena.allocator();

    // Re-init values with the freshly-reset arena
    values = Vapor.Array(ColumnValue).init(alloc);

    selected_schema = sc.get(current_table_name);

    for (new_columns.items) |col| {
        switch (col.type) {
            .string => {
                const string = alloc.create([]const u8) catch unreachable;
                string.* = "";
                values.append(ColumnValue{ .field = .{ .string = string } }) catch unreachable;
            },
            .uuid => {
                const string = alloc.create([]const u8) catch unreachable;
                string.* = "";
                values.append(ColumnValue{ .field = .{ .string = string } }) catch unreachable;
            },
            .int => {
                const int = alloc.create(i32) catch unreachable;
                int.* = 0;
                values.append(ColumnValue{ .field = .{ .number = int } }) catch unreachable;
            },
            .float => {
                const float = alloc.create(f32) catch unreachable;
                float.* = 0;
                values.append(ColumnValue{ .field = .{ .float = float } }) catch unreachable;
            },
            .datetime => {
                const date = alloc.create(Vapor.DateTime) catch unreachable;
                date.* = Vapor.DateTime.now();
                values.append(ColumnValue{ .field = .{ .date = date } }) catch unreachable;
            },
            .json => {
                const editor = alloc.create(JsonEditor) catch unreachable;
                editor.* = JsonEditor.init();
                values.append(.{ .json = editor }) catch unreachable;
            },
            .jsonb => {
                const editor = alloc.create(JsonEditor) catch unreachable;
                editor.* = JsonEditor.init();
                values.append(.{ .json = editor }) catch unreachable;
            },
            .interval => {
                const interval = alloc.create(Opaque.Interval) catch unreachable;
                interval.* = Opaque.Interval{ .months = 0, .days = 0, .microseconds = 0 };
                values.append(.{ .interval = interval }) catch unreachable;
            },
            else => {
                values.append(.{ .empty = {} }) catch unreachable;
            },
        }
    }

    if (item.value.type == .row) {
        sheet.open();
    }
}

fn toggleRowCol() void {
    std.log.info("toggleRowCol", .{});
}

var json_editor: JsonEditor = undefined;

fn submitColumnEdit() void {
    const idx = editing_column_index orelse {
        std.log.err("submitColumnEdit: no column selected", .{});
        return;
    };
    if (idx >= new_columns.items.len) return;

    const old_col = new_columns.items[idx];
    const allocator = Vapor.arena(.frame);

    const sql = SqlInsert.buildAlterColumnSql(allocator, .{
        .table_name = current_table_name,
        .old_name = old_col.name,
        .old_type = old_col.type,
        .old_primary = old_col.primary,
        .new_name = column_edit_name,
        .new_type = column_edit_type,
        .new_primary = column_edit_primary,
    });

    if (sql) |s| {
        std.log.info("ALTER SQL: {s}", .{s});
        // fetch("http://localhost:8080/sql_raw", .{
        //     .method = .POST,
        //     .use_credentials = true,
        //     .body = s,
        // }).handle(handleAlterResponse, .{});
    } else {
        // Only search/filter flags changed — update locally, no SQL needed.
        const persist = Vapor.arena(.persist);
        new_columns.items[idx] = .{
            .name = old_col.name,
            .type = old_col.type,
            .primary = old_col.primary,
            .allow_nullable = column_edit_nullable,
            .is_unique = column_edit_is_unique,
        };
        _ = persist;
        table.regenerate(new_columns.items, rows.items);
    }

    column_editor.close();
    editing_column_index = null;
}

fn handleAlterResponse(response: Vapor.Fetch.Result) void {
    switch (response) {
        .ok => {
            std.log.info("Column altered successfully", .{});
            // Re-fetch to pick up the new schema and rekeyed row data
            fetchTable(current_table_name);
        },
        .err => |resp| {
            std.log.err("Alter failed: {s}", .{resp.body});
            handleError(resp);
        },
    }
}

fn ColumnEditor(_: *Sheet) void {
    Stack()
        .width(.percent(100))
        .height(.percent(100))
        .layout(.top_left)
        .padding(.all(12))
        .spacing(32)
        .children({
        Stack()
            .width(.percent(100))
            .height(.expand)
            .layout(.top_left)
            .scroll(.scrollY())
            .spacing(32)
            .children({
            // Header
            Row().spacing(8).children({
                Text("Edit Column").font(18, 400, .palette(.text_color)).end();
            });

            // Name
            Stack().width(.percent(100)).spacing(8).children({
                Text("Name").font(14, 300, .palette(.text_color)).end();
                Field.create(.{
                    .label = "name",
                    .type = .string,
                    .value = .{ .string = &column_edit_name },
                }).Component(FieldComp);
            });

            // Type
            Stack().width(.percent(100)).spacing(8).children({
                Text("Type").font(14, 300, .palette(.text_color)).end();
                column_type_select.render();
            });

            // Flags — primary / search / filter
            Stack().width(.percent(100)).spacing(12).children({
                Row().width(.percent(100)).layout(.x_between_center).children({
                    Text("Primary key").font(14, 300, .palette(.text_color)).end();
                    Switch.render("col-edit-primary", togglePrimary, .{});
                });
                Row().width(.percent(100)).layout(.x_between_center).children({
                    Text("Nullable").font(14, 300, .palette(.text_color)).end();
                    Switch.render("col-edit-nullable", toggleNullable, .{});
                });
                Row().width(.percent(100)).layout(.x_between_center).children({
                    Text("Is Unique").font(14, 300, .palette(.text_color)).end();
                    Switch.render("col-edit-is-unique", toggleIsUnique, .{});
                });
            });
        });

        Row()
            .width(.percent(100))
            .height(.percent(10))
            .layout(.bottom_right)
            .mb(32)
            .spacing(8)
            .children({
            Button(cancelColumnEdit, .{})
                .background(.palette(.tint))
                .textColor(.palette(.background))
                .child(
                Text("Cancel").fontSize(14),
            );
            Button(submitColumnEdit, .{})
                .background(.palette(.tint))
                .textColor(.palette(.background))
                .child(
                Text("Save Changes").fontSize(14),
            );
        });
    });
}

fn cancelColumnEdit() void {
    column_edit_name = "";
    column_edit_type = .string;
    column_edit_primary = false;
    column_edit_nullable = false;
    column_edit_is_unique = false;
    column_type_select.default(.{ .label = @tagName(column_edit_type), .value = column_edit_type });
    column_edit_primary = false;
    column_edit_nullable = false;
    column_edit_is_unique = false;
    column_editor.close();
}

fn AddRowEditor(_: *Sheet) void {
    const sc = selected_schema orelse return;
    Stack()
        .width(.percent(100))
        .height(.percent(100))
        .layout(.top_left)
        .padding(.all(12))
        .spacing(32)
        .children({
        Stack()
            .width(.percent(100))
            .height(.expand)
            .layout(.top_left)
            .scroll(.scrollY())
            .spacing(24)
            .children({
            for (new_columns.items, 0..) |col, i| {
                const schema_val = sc.rows.items[i];
                Stack()
                    .width(.percent(100))
                    .spacing(8)
                    .layout(.left_center)
                    .children({
                    Row().spacing(8).children({
                        if (schema_val.is_primary_key) Icon(.plugin).fontSize(16).end() else Vapor.Null();
                        Text(col.name).font(16, 300, .palette(.text_color)).end();
                        Text(@tagName(col.type)).font(16, 300, .palette(.tint)).end();
                    });
                    switch (col.type) {
                        .string => {
                            Field.create(.{
                                .label = "string",
                                .type = .string,
                                .value = values.items[i].field,
                                .placeholder = .{ .string = schema_val.default },
                            })
                                .Component(FieldComp);
                        },
                        .int => {
                            Field.create(.{ .label = "int", .type = .number, .value = values.items[i].field })
                                .Component(FieldComp);
                        },
                        .float => {
                            Field.create(.{ .label = "float", .type = .float, .value = values.items[i].field })
                                .Component(FieldComp);
                        },
                        .boolean => {
                            Switch.render("row-bool-switch", toggleRowCol, .{});
                        },
                        .datetime => {
                            Row()
                                .pos(.relative)
                                .width(.percent(100))
                                .children({
                                Row()
                                    .layout(.left_center)
                                    .width(.percent(100))
                                    .children({
                                    Field.create(.{
                                        .label = "date",
                                        .value = values.items[i].field,
                                        .placeholder = .{ .string = "dd/mm/yyyy, --:--:--" },
                                        .type = .date,
                                    })
                                        .Component(FieldComp);
                                });
                            });
                        },
                        .jsonb => {
                            Row()
                                .width(.percent(100))
                                .height(.px(256))
                                .children({
                                values.items[i].json.render();
                            });
                        },
                        .interval => {
                            Row()
                                .width(.percent(100))
                                .height(.px(256))
                                .children({
                                values.items[i].interval.render(FieldComp);
                            });
                        },
                        .uuid => {
                            Field.create(.{
                                .label = "uuid",
                                .type = .string,
                                .value = values.items[i].field,
                                .placeholder = .{ .string = schema_val.default },
                            })
                                .Component(FieldComp);
                        },
                        else => {},
                    }
                });
            }
        });
        Row()
            .width(.percent(100))
            .layout(.bottom_right)
            .spacing(8)
            .mb(32)
            .children({
            Button(submitNewRow, .{})
                .background(.palette(.tint))
                .textColor(.palette(.background))
                .height(.px(36))
                .layout(.center)
                .pointer()
                .spacing(8)
                .items(.{
                Text("Submit ⌘ + Enter")
                    .fontSize(14),
            });
            Button(Sheet.close, .{&sheet})
                .background(.palette(.text))
                .textColor(.palette(.background))
                .height(.px(36))
                .layout(.center)
                .pointer()
                .spacing(8)
                .items(.{
                Text("Cancel")
                    .fontSize(14),
            });
        });
    });
}

fn submitNewRow() void {
    if (new_columns.items.len == 0) return;
    if (values.items.len != new_columns.items.len) {
        std.log.err("submitNewRow: column/value count mismatch", .{});
        return;
    }

    const allocator = Vapor.arena(.frame);

    const sql = SqlInsert.buildInsertSql(
        allocator,
        current_table_name,
        new_columns.items,
        values.items,
    ) orelse {
        std.log.err("submitNewRow: no insertable columns", .{});
        return;
    };

    std.log.info("INSERT SQL: {s}", .{sql});

    fetch(backend.url("/sql_raw"), .{
        .method = .POST,
        .use_credentials = true,
        .body = sql,
    }).handle(handleInsertResponse, .{});

    sheet.close();
}

fn handleInsertResponse(response: Vapor.Fetch.Result) void {
    switch (response) {
        .ok => {
            std.log.info("Row inserted successfully", .{});
            // Re-fetch the current table to show the new row
            fetchTable(current_table_name);
        },
        .err => |resp| {
            std.log.err("Insert failed: {s}", .{resp.body});
            handleError(resp);
        },
    }
}
fn onSelectTable(_: *Opaque.StringSelect, item: *Opaque.StringSelect.Item) void {
    current_table_name = item.value; // ← NEW: remember which table
    Vapor.lib.store("ryven.current_selected_table", current_table_name);
    row_offset = 0;
    fetchTable(item.value);
}

fn refresh() void {
    fetchTable(current_table_name);
}

/// The table is read a batch at a time: the backend answers at most this
/// many rows, and the table pages through them here.
const batch_rows = 1000;
/// Where the batch shown starts.
var row_offset: usize = 0;
/// Whether rows follow the batch shown.
var more_rows = false;

fn nextBatch() void {
    row_offset += batch_rows;
    fetchTable(current_table_name);
}

fn previousBatch() void {
    row_offset -|= batch_rows;
    fetchTable(current_table_name);
}

var table_fetch: ?*Vapor.Fetch.Request = null;
/// The batch at `row_offset`, in the order Postgres reads the table. One
/// row past the batch is asked for, so the answer says whether more follow.
fn fetchTable(table_name: []const u8) void {
    if (table_name.len == 0) return;
    table_fetch = fetch(backend.url("/sql_raw"), .{
        .method = .POST,
        .use_credentials = true,
        .body = Vapor.fmtln("select * from {s} limit {d} offset {d}", .{ table_name, batch_rows + 1, row_offset }),
    });
    table_fetch.?.handle(handleResponse, .{});
}

// ============================================================================
// DATA FETCHING
// ============================================================================

const fetch = Vapor.Fetch.Request.fetch;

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
var err_response: ?ErrResponse = null;

var requesting: bool = false;

/// Kicks off a POST to the SQL endpoint. The response is handled async.
/// Top-level response router.
fn handleResponse(response: Vapor.Fetch.Result) void {
    switch (response) {
        .ok => |resp| handleSuccess(resp),
        .err => |resp| handleError(resp),
    }
    requesting = false;
}

/// Parses a backend error body into `ErrResponse`.
fn handleError(resp: Vapor.Fetch.ErrorResponse) void {
    err_response = Vapor.Kit.Json.parse(ErrResponse, resp.body, .view) catch |err| {
        std.log.err("Failed to parse error response: {any}", .{err});
        return;
    };
}

/// Parses a successful SQL response, rebuilds columns + rows, and refreshes
/// the table widget.
fn handleSuccess(resp: Vapor.Fetch.Response) void {
    const allocator = Vapor.arena(.persist);
    // The backend drops the row past the batch, and says it did.
    const Truncated = struct { truncated: bool = false };
    more_rows = if (std.json.parseFromSliceLeaky(Truncated, Vapor.arena(.frame), resp.body, .{ .ignore_unknown_fields = true })) |t| t.truncated else |_| false;

    var result = Deserializer.QueryResult.fromJson(allocator, resp.body) catch |err| {
        std.log.err("Failed to parse result: {any} {s}", .{ err, resp.body });
        return;
    };
    defer result.deinit(allocator);

    // Free previous result data before populating new data.
    freeResultData(allocator);

    // Rows went since this batch was chosen: back to the first.
    if (result.rows.len == 0 and row_offset > 0) {
        row_offset = 0;
        fetchTable(current_table_name);
        return;
    }
    if (result.rows.len == 0) {
        for (result.columns) |col| {
            new_columns.append(.{
                .name = allocator.dupe(u8, col.name) catch unreachable,
                .type = col.oid.columnType(),
            }) catch unreachable;
        }
        table.regenerate(new_columns.items, &.{});
        err_response = .{
            .message = "No results found",
            .code = "200",
            .severity = "INFO",
        };
        return;
    } else {
        err_response = null;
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
                select_columns.append(name) catch unreachable;
                break :blk name;
            } else new_columns.items[col_idx].name;

            ResultStore.putTypedValue(&dynamic_row, col_name, val, allocator);
        }

        rows.append(dynamic_row) catch unreachable;
    }

    table.regenerate(new_columns.items, rows.items);
    search_select_columns.reset(select_columns.items);
    search_select_columns.default(select_columns.items[0]);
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

/// Maps a raw SQL value (from the deserializer) to the Opaque `Value` union
/// and inserts it into the dynamic row under `col_name`.
pub fn fetchSchemas() void {
    fetch(backend.url("/sql_schemas"), .{
        .method = .GET,
        .use_credentials = true,
    }).handle(handleSchemaResponse, .{});
}

fn handleSchemaResponse(response: Vapor.Fetch.Result) void {
    switch (response) {
        .ok => |resp| handleSchemaSuccess(resp),
        .err => |resp| handleError(resp),
    }
}

fn handleSchemaSuccess(resp: Vapor.Fetch.Response) void {
    const allocator = Vapor.arena(.persist);

    var result = Deserializer.QueryResult.fromJson(allocator, resp.body) catch |err| {
        std.log.err("Failed to parse result: {any} {s}", .{ err, resp.body });
        return;
    };
    defer result.deinit(allocator);
    var names: Vapor.Array([]const u8) = .init(allocator);
    defer names.deinit();

    var sc = schemas orelse return;

    var schema: *Schema = undefined;

    for (result.rows) |row| {
        for (row, 0..) |val, col_idx| {
            const col_name = result.columns[col_idx].name;
            if (std.mem.eql(u8, col_name, "table_name")) {
                const table_name = val.text;
                // Only add if not already in the list
                var already_exists = false;
                for (names.items) |existing| {
                    if (std.mem.eql(u8, existing, table_name)) {
                        already_exists = true;
                        break;
                    }
                }
                if (!already_exists) {
                    names.append(Vapor.dupe(table_name, .persist)) catch unreachable;
                }
            }

            if (std.mem.eql(u8, col_name, "table_name")) {
                schema = sc.getPtr(val.text) orelse blk: {
                    const name = Vapor.dupe(val.text, .persist);
                    sc.put(
                        name,
                        Schema{ .rows = Vapor.Array(SchemaColumn).init(allocator) },
                    ) catch unreachable;
                    break :blk sc.getPtr(val.text) orelse unreachable;
                };
                continue;
            }

            if (std.mem.eql(u8, col_name, "column_name")) {
                schema.rows.append(.{
                    .name = Vapor.dupe(val.text, .persist),
                }) catch unreachable;
            }

            if (std.mem.eql(u8, col_name, "data_type")) {
                schema.rows.items[schema.rows.items.len - 1].type = Vapor.dupe(val.text, .persist);
            }

            if (std.mem.eql(u8, col_name, "column_default")) {
                switch (val) {
                    .text => |text| {
                        schema.rows.items[schema.rows.items.len - 1].default = Vapor.dupe(text, .persist);
                    },
                    .null_ => {
                        schema.rows.items[schema.rows.items.len - 1].default = "NULL";
                    },
                    else => {},
                }
            }

            if (std.mem.eql(u8, col_name, "is_primary_key")) {
                switch (val) {
                    .bool_ => |b| {
                        schema.rows.items[schema.rows.items.len - 1].is_primary_key = b;
                    },
                    else => {},
                }
            }
        }
    }
    // The remembered table may be gone, or belong to another database.
    if (!sc.contains(current_table_name)) {
        current_table_name = if (names.items.len > 0) names.items[0] else "";
    }
    select_table.reset(names.items);
    select_table.default(current_table_name);

    schemas = sc;
    fetchTable(current_table_name);
}

// ============================================================================
// DOWNLOAD
// ============================================================================

pub fn downloadJson() void {
    table.download(.json);
}

var selected_column: usize = 0;
fn onSearch(evt: *Vapor.Event) void {
    table.onSearch(evt.text(), selected_column);
}

fn onSelect(_: *StringSelect, item: *StringSelect.Item) void {
    for (new_columns.items, 0..) |column, i| {
        if (std.mem.eql(u8, column.name, item.value)) {
            selected_column = i;
        }
    }
}

fn FieldComp(field: *Field) Vapor.Builder(.pure) {
    const is_focused = field.is_focused;
    return Stack()
        .width(.percent(100))
        .spacing(8)
        .pos(.relative)
        .height(.px(32))
        .border(.sharp(.all(1), if (is_focused) .palette(.tint) else .palette(.border_color_light)))
        .background(field.background);
}

fn InsertComponent(select: *Select(Insert)) void {
    for (select.groups.items) |*group| {
        for (group.items) |*item| {
            const rotation: f16 = if (std.mem.indexOf(u8, item.value.title, "Column") == null) 0 else 90;
            Vapor.Button(onSelectInsert, .{item})
                .width(.px(320))
                .hover(.{
                    .background = .palette(.tint),
                    .text_color = .palette(.background),
                })
                .layout(.left_center)
                .children({
                Row()
                    .inlineStyle("text-align: left;", .{})
                    .width(.px(320))
                    .hover(.{
                        .background = .palette(.tint),
                        .text_color = .palette(.background),
                    })
                    .padding(.xy(12, 8))
                    .spacing(8)
                    .layout(.left_center)
                    .children({
                    Icon(item.value.icon)
                        .transform(.rotateXYZ(0, 0, rotation))
                        .font(14, 300, null)
                        .end();
                    Stack()
                        .width(.percent(100))
                        .children({
                        Text(item.value.title)
                            .font(12, 300, null)
                            .end();
                        Text(item.value.description)
                            .font(10, 400, null)
                            .end();
                    });
                });
            });
        }
    }
}

fn FilterBtn() void {
    Row()
        .background(.transparent)
        .children({
        Row()
            .width(.px(32))
            .height(.px(32))
            .background(if (filtering) .hex("#222160") else .transparent)
            .edges("divider")
            .border(.sharp(.all(1), .palette(.border_color_light)))
            .textColor(if (filtering) .white else .palette(.text_color))
            .layout(.center)
            .hover(.{
                .background = .palette(.tint),
                .text_color = .palette(.background),
                .border = .{ .color = .palette(.tint) },
            })
            // .edges("button")
            .children({
            Icon(.funnel)
                .font(14, 300, null)
                .end();
        });
    });
}

var current_filter: []const u8 = "=";

const options: []const []const u8 = &.{ "=", "<", ">", "<=", ">=", "!=" };

fn FilterIcon() void {
    Row()
        .width(.px(32))
        .height(.px(32))
        .border(.sharp(.all(1), .palette(.border_color_light)))
        .layout(.center)
        .hover(.{
            .background = .palette(.tint),
            .text_color = .palette(.background),
        })
        .children({
        Text(current_filter)
            .font(14, 300, null)
            .end();
    });
}

fn FilterSelectComponent() void {
    Row()
        .border(.sharp(.all(1), .palette(.border_color_light)))
        .background(.palette(.background))
        .width(.fit)
        .children({
        Row()
            .width(.percent(100))
            .padding(.xy(12, 8))
            .spacing(8)
            .layout(.left_center)
            .children({
            for (options) |option| {
                Row()
                    .width(.px(32))
                    .height(.px(32))
                    .background(.transparent)
                    // .border(.sharp(.all(1), .palette(.border_color_light)))
                    .layout(.center)
                    .hover(.{
                        .background = .palette(.tint),
                        .text_color = .palette(.background),
                    })
                    // .edges("button")
                    .children({
                    Text(option)
                        .layout(.left_center)
                        .font(14, 300, null)
                        .end();
                });
            }
        });
    });
}

fn FilterComponent() void {
    Row()
        .background(.palette(.background))
        .margin(.{ .left = -32 })
        .width(.px(400))
        .children({
        Row()
            .width(.percent(100))
            .padding(.xy(12, 8))
            .spacing(8)
            .layout(.left_center)
            .children({
            PopOver.create(.{ .position = .bottom })
                .Trigger(FilterIcon, .{})
                .Component(FilterSelectComponent, .{})
                .end();

            Row().width(.grow).children({
                Field.create(.{ .label = "value", .value = .{ .string = &query }, .on_change = onSearch })
                    .Component(FieldComp);
            });
        });
    });
}

var filtering: bool = false;
fn onFilterTrigger() void {
    filtering = !filtering;
}

/// Mount hook — fetches the schema, and then the current table's rows.
fn mount() void {
    fetchSchemas();
}

// ============================================================================
// COMPONENTS
// ============================================================================
/// Which 1,000 rows are shown, and the way to the others.
fn Batches() void {
    Row()
        .width(.percent(100))
        .layout(.left_center)
        .spacing(12)
        .children({
        Vapor.TextFmt("Rows {d}–{d}{s}", .{ row_offset + 1, row_offset + rows.items.len, if (more_rows) "; more follow" else "" })
            .font(14, 300, .palette(.text_color))
            .end();
        if (row_offset > 0) {
            Button(previousBatch, .{})
                .padding(.xy(10, 4))
                .border(.thin(.palette(.text_color)))
                .background(.transparent)
                .pointer()
                .children({
                Text("Previous 1,000").font(14, 300, .palette(.text_color)).end();
            });
        }
        if (more_rows) {
            Button(nextBatch, .{})
                .padding(.xy(10, 4))
                .border(.thin(.palette(.text_color)))
                .background(.transparent)
                .pointer()
                .children({
                Text("Next 1,000").font(14, 300, .palette(.text_color)).end();
            });
        }
    });
}

pub fn render() void {
    Stack()
        .onMount(mount, .{})
        .width(.percent(100))
        .padding(.all(28))
        .responsive(.mobile, .{ .padding = .all(12) })
        .scroll(.none())
        .spacing(8)
        .fontFamily("Montserrat")
        .children({
        if (show_row_options) {
            Row()
                .width(.percent(100))
                .layout(.left_center)
                .height(.px(36))
                .spacing(8)
                .children({
                Button(deleteRow, .{})
                    .background(.palette(.tint))
                    .textColor(.palette(.background))
                    .height(.px(36))
                    .layout(.center)
                    .pointer()
                    .spacing(8)
                    .items(.{
                    Vapor.Icon(.trash)
                        .font(14, 300, .palette(.background)),
                    Text("Delete")
                        .fontSize(14),
                });

                Button(downloadJson, .{})
                    .background(.palette(.tint))
                    .height(.px(36))
                    .width(.px(36))
                    .layout(.center)
                    .padding(.all(0))
                    .pointer()
                    .children({
                    Vapor.Icon(.filetype_json)
                        .font(14, 300, .palette(.background))
                        .end();
                });
            });
        } else {
            // On a phone it wraps: the filter and the search, then the
            // columns, then the table.
            Row()
                .width(.percent(100))
                .layout(.left_center)
                .spacing(8)
                .height(.px(36))
                .responsive(.mobile, .{ .flex_wrap = .wrap, .size = .h(.auto) })
                .children({
                PopOver.create(.{ .position = .bottom_right, .on_trigger = onFilterTrigger })
                    .Trigger(FilterBtn, .{})
                    .Component(FilterComponent, .{})
                    .end();

                Row()
                    .width(.percent(30))
                    .responsive(.mobile, .{ .size = .w(.grow) })
                    .layout(.left_center)
                    .children({
                    Field.create(.{ .label = "Search...", .value = .{ .string = &search_query }, .on_change = onSearch })
                        .Component(FieldComp);
                });
                Row()
                    .width(.percent(20))
                    .responsive(.mobile, .{ .size = .w(.percent(100)) })
                    .layout(.left_center)
                    .spacing(8)
                    .children({
                    search_select_columns.render();
                    Stack()
                        .width(.expand)
                        .spacing(4)
                        .pos(.relative)
                        .layout(.left_center)
                        .children({
                        insert_columns.renderTrigger();
                        insert_columns.renderSelectByComponent(InsertComponent);
                    });
                });
                Row()
                    .width(.expand)
                    .responsive(.mobile, .{ .size = .w(.percent(100)) })
                    .layout(.right_center)
                    .spacing(16)
                    .children({
                    Row()
                        .width(.percent(25))
                        .responsive(.mobile, .{ .size = .w(.grow) })
                        .layout(.right_center)
                        .children({
                        select_table.render();
                    });
                    Button(refresh, .{})
                        .background(.palette(.tint))
                        .height(.px(32))
                        .width(.px(32))
                        .layout(.center)
                        .padding(.all(0))
                        .pointer()
                        .children({
                        Vapor.Icon(.arrow_clockwise)
                            .font(14, 300, .palette(.background))
                            .end();
                    });
                });
            });
        }
        if (requesting) {
            Row()
                .layout(.center)
                .width(.expand)
                .height(.expand)
                .children({
                Vapor.Svg(.{ .svg = @embedFile("loader.svg"), .override = true })
                    .size(.squarePx(42))
                    .end();
            });
        } else if (err_response) |err| {
            Row()
                .layout(.center)
                .width(.expand)
                .height(.expand)
                .children({
                Stack()
                    .spacing(8)
                    .width(.percent(40))
                    .height(.px(200))
                    .border(.thin(.palette(.text_color)))
                    .padding(.all(8))
                    .children({
                    Vapor.TextFmt("{s} {s}", .{ err.code, err.severity })
                        .font(16, 300, .palette(.text_color))
                        .end();
                    Text(err.message)
                        .font(14, 300, .palette(.text_color))
                        .end();
                });
            });
        } else {
            table.render();
            if (row_offset > 0 or more_rows) Batches();
        }
    });
    sheet.render();
    column_editor.render();
}
