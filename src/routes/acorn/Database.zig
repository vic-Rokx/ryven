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
const JsonEditor = @import("JsonEditor.zig");
const QueryStore = @import("QueryStore.zig");
const Overview = @import("Overview.zig");
const sql_edit = @import("sql_edit.zig");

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
    nullable: bool = true,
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
    // A double-click on a cell opens its row in the row editor.
    table.on_item_click = onCellOpen;
    row_arena = std.heap.ArenaAllocator.init(Vapor.lib.allocator_global);
    row_read.arena = .init(Vapor.lib.allocator_global);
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

/// The selection bar's button: the row last picked, in the row editor,
/// where it can be changed or deleted.
fn editSelectedRow() void {
    if (selected_row) |row| openRow(row);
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
        // Not run from here: a change of structure is read first, and run
        // in the editor.
        QueryStore.addQueryWith(Vapor.fmtln("{s};", .{s}));
        column_editor.close();
        editing_column_index = null;
        Vapor.navigate("/sql_editor");
        return;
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
                Text("Open the SQL in the editor").fontSize(14),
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

            if (std.mem.eql(u8, col_name, "is_nullable")) {
                switch (val) {
                    .text => |t| schema.rows.items[schema.rows.items.len - 1].nullable = std.mem.eql(u8, t, "YES"),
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
    // For `Overview.read_only`, which the row editor follows.
    Overview.loadConnection();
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
                Button(editSelectedRow, .{})
                    .background(.palette(.tint))
                    .textColor(.palette(.background))
                    .height(.px(36))
                    .layout(.center)
                    .pointer()
                    .spacing(8)
                    .items(.{
                    Vapor.Icon(.pencil_square)
                        .font(14, 300, .palette(.background)),
                    Text("Edit row")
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
    row_sheet.render();
}

// ============================================================================
// ROW EDITOR
// ============================================================================
//
// One row, read fresh by its primary key with every column as text, to
// change or delete. The SQL (sql_edit.zig) is shown before it runs, and
// runs through /sql_raw, so READ_ONLY and the sign-in hold for it as for
// the editor. A table without a primary key has no way to name one row,
// so its rows are not edited here.

const mono = "IBM Plex Mono,monospace";

var row_sheet: Sheet = .{ .content = RowEditor, .size = 560 };
/// Holds the row: its key, fields and drafts. Reset for each row opened.
var row_arena: std.heap.ArenaAllocator = undefined;
/// The row as read: `{columns, rows}` with one row, or none when it has gone.
var row_read: Overview.Section = .{ .path = "/sql_raw" };

const RowField = struct {
    column: []const u8,
    data_type: []const u8,
    primary: bool,
    nullable: bool,
    /// As Postgres wrote it; null for NULL.
    original: ?[]const u8,
    draft: []const u8,
    is_null: bool,

    fn changed(f: RowField) bool {
        if (f.is_null) return f.original != null;
        const o = f.original orelse return true;
        return !std.mem.eql(u8, o, f.draft);
    }

    fn isBoolean(f: RowField) bool {
        return std.mem.eql(u8, f.data_type, "boolean");
    }
};

var row_table: []const u8 = "";
var row_key: []sql_edit.Pair = &.{};
var row_fields: []RowField = &.{};
/// Delete was pressed once, to be pressed again.
var confirm_delete = false;
var row_sending = false;

/// The table's double-click hands over the cell's value; its row is the
/// one that holds it.
fn onCellOpen(value: *Value) void {
    for (rows.items) |*row| {
        var it = row.valueIterator();
        while (it.next()) |v| {
            if (v == value) return openRow(row);
        }
    }
}

fn openRow(row: *DynamicRow) void {
    const sc = schemas orelse return;
    const schema = sc.get(current_table_name) orelse return;
    _ = row_arena.reset(.retain_capacity);
    const arena = row_arena.allocator();

    var key: std.ArrayList(sql_edit.Pair) = .empty;
    var names: std.ArrayList([]const u8) = .empty;
    for (schema.rows.items) |col| {
        names.append(arena, col.name) catch return;
        if (!col.is_primary_key) continue;
        const v = row.get(col.name) orelse return;
        key.append(arena, .{ .column = col.name, .value = arena.dupe(u8, v.toString()) catch return }) catch return;
    }
    if (key.items.len == 0) {
        Toast.err(.{ .title = "No primary key", .description = "Its rows cannot be told apart, so they are not edited here. The SQL editor can change them." });
        return;
    }
    row_table = arena.dupe(u8, current_table_name) catch return;
    row_key = key.items;
    row_fields = &.{};
    confirm_delete = false;
    row_sending = false;
    row_read.state = .loading;
    const sql = sql_edit.selectRow(arena, "public", row_table, names.items, row_key) catch return;
    fetch(backend.url("/sql_raw"), .{
        .method = .POST,
        .use_credentials = true,
        .body = sql,
    }).handle(takeRow, .{});
    row_sheet.open();
}

fn takeRow(result: Vapor.Fetch.Result) void {
    Overview.Section.take(result, &row_read);
    const a = switch (row_read.state) {
        .ready => |a| a,
        else => return,
    };
    if (a.rows.len == 0) return;
    const arena = row_arena.allocator();
    const schema = (schemas orelse return).get(row_table) orelse return;
    const fields = arena.alloc(RowField, schema.rows.items.len) catch return;
    for (schema.rows.items, fields) |col, *f| {
        const original: ?[]const u8 = switch (a.get(a.rows[0], col.name)) {
            .string => |t| arena.dupe(u8, t) catch return,
            else => null,
        };
        f.* = .{
            .column = col.name,
            .data_type = col.type,
            .primary = col.is_primary_key,
            .nullable = col.nullable,
            .original = original,
            .draft = original orelse "",
            .is_null = original == null,
        };
    }
    row_fields = fields;
}

fn setDraft(index: usize, evt: *Vapor.Event) void {
    if (index >= row_fields.len) return;
    row_fields[index].draft = row_arena.allocator().dupe(u8, evt.text()) catch return;
    row_fields[index].is_null = false;
}

fn setBoolean(index: usize, value: ?[]const u8) void {
    if (index >= row_fields.len) return;
    row_fields[index].is_null = value == null;
    row_fields[index].draft = value orelse "";
}

fn toggleNull(index: usize) void {
    if (index >= row_fields.len) return;
    row_fields[index].is_null = !row_fields[index].is_null;
}

/// The changed columns, as `SET` takes them.
fn changes(arena: std.mem.Allocator) []sql_edit.Pair {
    var set: std.ArrayList(sql_edit.Pair) = .empty;
    for (row_fields) |f| {
        if (!f.changed()) continue;
        set.append(arena, .{ .column = f.column, .value = if (f.is_null) null else f.draft }) catch return &.{};
    }
    return set.items;
}

const RowWrite = enum { update, delete };

fn saveRow() void {
    const arena = Vapor.arena(.frame);
    const set = changes(arena);
    if (set.len == 0 or row_sending) return;
    const sql = sql_edit.updateCounted(arena, "public", row_table, set, row_key) catch return;
    sendRow(sql, .update);
}

fn deleteRow() void {
    if (row_sending) return;
    if (!confirm_delete) {
        confirm_delete = true;
        return;
    }
    const sql = sql_edit.deleteCounted(Vapor.arena(.frame), "public", row_table, row_key) catch return;
    sendRow(sql, .delete);
}

fn sendRow(sql: []const u8, write: RowWrite) void {
    row_sending = true;
    fetch(backend.url("/sql_raw"), .{
        .method = .POST,
        .use_credentials = true,
        .body = sql,
    }).handle(rowWritten, .{write});
}

/// One row, `changed`: 1, or 0 when the row was changed or deleted since
/// it was read. Postgres's refusal (a constraint, a type, READ_ONLY) is
/// shown as it said it.
fn rowWritten(result: Vapor.Fetch.Result, write: RowWrite) void {
    row_sending = false;
    confirm_delete = false;
    switch (result) {
        .ok => |resp| {
            if (std.mem.indexOf(u8, resp.body, "[[1]]") == null) {
                Toast.err(.{ .title = "Nothing changed", .description = "The row was changed or deleted since it was opened. Refresh the table." });
                return;
            }
            Toast.success(.{ .title = if (write == .update) "Saved" else "Deleted", .description = if (write == .update) "The row was changed" else "The row was deleted" });
            row_sheet.close();
            fetchTable(current_table_name);
        },
        .err => |resp| {
            const Pg = struct { code: []const u8 = "", message: []const u8 = "" };
            const pg = std.json.parseFromSliceLeaky(Pg, Vapor.arena(.frame), resp.body, .{ .ignore_unknown_fields = true }) catch Pg{ .message = resp.body };
            // 25006: read-only. Postgres names the statement around the
            // change (a SELECT), which says nothing here.
            if (std.mem.eql(u8, pg.code, "25006")) {
                Toast.err(.{ .title = "Read-only", .description = "The dashboard is read-only (READ_ONLY=1); nothing was changed" });
                return;
            }
            Toast.err(.{ .title = "Postgres refused", .description = if (pg.message.len > 0) pg.message else "The backend could not be reached" });
        },
    }
}

fn closeRow() void {
    confirm_delete = false;
    row_sheet.close();
}

fn RowEditor(_: *Sheet) void {
    Stack()
        .width(.percent(100))
        .height(.percent(100))
        .layout(.top_left)
        .padding(.all(16))
        .spacing(20)
        .children({
        Stack()
            .spacing(6)
            .children({
            Text(Vapor.fmtln("Row in {s}", .{row_table})).font(18, 400, .palette(.text_color)).end();
            Text(keyText()).fontFamily(mono).font(13, 300, Theme.text_muted).inlineStyle("overflow-wrap: anywhere;", .{}).end();
        });
        switch (row_read.state) {
            .loading => Text("Loading…").font(14, 300, Theme.text_secondary).end(),
            .failed => |f| Overview.Problem(f.message),
            .ready => |a| if (a.rows.len == 0)
                Overview.Problem("This row is gone: it was changed or deleted since the table was read. Refresh the table.")
            else
                RowFields(),
        }
    });
}

/// "id = 5", or "shop = 7, sku = A-1".
fn keyText() []const u8 {
    var out: std.Io.Writer.Allocating = .init(Vapor.arena(.frame));
    for (row_key, 0..) |k, i| {
        if (i > 0) out.writer.writeAll(", ") catch {};
        out.writer.print("{s} = {s}", .{ k.column, k.value orelse "NULL" }) catch {};
    }
    return out.written();
}

fn RowFields() void {
    const set = changes(Vapor.arena(.frame));
    Stack()
        .width(.percent(100))
        .height(.expand)
        .scroll(.scrollY())
        .spacing(18)
        .children({
        for (row_fields, 0..) |f, i| FieldEditor(f, i);
    });
    if (set.len > 0) {
        if (sql_edit.update(Vapor.arena(.frame), "public", row_table, set, row_key)) |sql|
            Text(sql)
                .fontFamily(mono)
                .font(12, 400, .palette(.background))
                .background(.palette(.text_color))
                .padding(.xy(12, 10))
                .inlineStyle("white-space: pre-wrap; overflow-wrap: anywhere; width: 100%;", .{})
                .end()
        else |_| {}
    }
    if (Overview.read_only) {
        Row()
            .width(.percent(100))
            .layout(.x_between_center)
            .spacing(8)
            .mb(24)
            .children({
            Text("The dashboard is read-only (READ_ONLY=1): the row can be read here, not changed.").font(13, 300, Theme.text_muted).end();
            RowButton(closeRow, .{}, "Close", .x_circle, .plain);
        });
        return;
    }
    Row()
        .width(.percent(100))
        .layout(.x_between_center)
        .wrap(.wrap)
        .spacing(8)
        .mb(24)
        .children({
        RowButton(deleteRow, .{}, if (confirm_delete) "Delete? Press again" else "Delete row", .trash, .danger);
        Row().spacing(8).children({
            RowButton(closeRow, .{}, "Cancel", .x_circle, .plain);
            RowButton(saveRow, .{}, if (row_sending) "Saving…" else if (set.len == 0) "No changes" else Vapor.fmtln("Save {d} change{s}", .{ set.len, if (set.len == 1) "" else "s" }), .check, if (set.len == 0) .plain else .solid);
        });
    });
}

fn FieldEditor(f: RowField, i: usize) void {
    Stack()
        .width(.percent(100))
        .spacing(6)
        .children({
        Row()
            .width(.percent(100))
            .layout(.left_center)
            .spacing(8)
            .children({
            Text(f.column).fontFamily(mono).font(14, 400, .palette(.text_color)).end();
            Text(f.data_type).font(12, 300, Theme.text_muted).end();
            if (f.primary) Text("primary key").font(11, 400, .palette(.tint)).end();
            if (f.changed()) Text("changed").font(11, 400, .palette(.danger)).end();
        });
        if (f.isBoolean()) {
            Row().spacing(8).children({
                Choice(i, "true", f);
                Choice(i, "false", f);
                if (f.nullable) Choice(i, null, f);
            });
        } else {
            Row()
                .width(.percent(100))
                .spacing(8)
                .layout(.left_center)
                .children({
                TextArea()
                    .val(&row_fields[i].draft)
                    .onEvent(.input, setDraft, .{i})
                    .ariaLabel(f.column)
                    .attribute("spellcheck", "false")
                    .attribute("rows", if (f.draft.len > 60) "4" else "1")
                    .attribute("placeholder", if (f.is_null) "NULL" else "")
                    .width(.expand)
                    .padding(.xy(10, 8))
                    .fontFamily(mono)
                    .font(13, 400, if (f.is_null) Theme.text_muted else .palette(.text_color))
                    .background(.transparent)
                    .border(.thin(if (f.changed()) .palette(.danger) else .palette(.border_color_light)))
                    .resize(.vertical)
                    .end();
                if (f.nullable) {
                    Button(toggleNull, .{i})
                        .ariaLabel(if (f.is_null) "Give it a value" else "Set it to NULL")
                        .padding(.xy(10, 8))
                        .pointer()
                        .background(if (f.is_null) .palette(.text_color) else .transparent)
                        .textColor(if (f.is_null) .palette(.background) else .palette(.text_color))
                        .border(.thin(.palette(.border_color_light)))
                        .children({
                        Text("NULL").fontFamily(mono).font(12, 400, null).end();
                    });
                }
            });
        }
    });
}

/// One of a boolean's values; null for NULL.
fn Choice(i: usize, value: ?[]const u8, f: RowField) void {
    const chosen = if (value) |v| !f.is_null and std.mem.eql(u8, f.draft, v) else f.is_null;
    Button(setBoolean, .{ i, value })
        .ariaLabel(Vapor.fmtln("{s}: {s}", .{ f.column, value orelse "NULL" }))
        .padding(.xy(12, 6))
        .pointer()
        .background(if (chosen) .palette(.text_color) else .transparent)
        .textColor(if (chosen) .palette(.background) else .palette(.text_color))
        .border(.thin(.palette(.border_color_light)))
        .children({
        Text(value orelse "NULL").fontFamily(mono).font(13, 400, null).end();
    });
}

const Look = enum { solid, plain, danger };

fn RowButton(comptime action: anytype, args: anytype, label: []const u8, icon: Vapor.IconTokens, look: Look) void {
    const color: Vapor.Types.Color = switch (look) {
        .danger => .palette(.danger),
        else => .palette(.text_color),
    };
    Button(action, args)
        .ariaLabel(label)
        .layout(.center)
        .spacing(6)
        .padding(.xy(12, 8))
        .pointer()
        .background(if (look == .solid) color else .transparent)
        .textColor(if (look == .solid) .palette(.background) else color)
        .border(.thin(if (look == .plain) .palette(.border_color_light) else color))
        .children({
        Icon(icon).font(13, 400, null).end();
        Text(label).font(13, 300, null).inlineStyle("white-space: nowrap;", .{}).end();
    });
}
