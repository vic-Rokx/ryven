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
const ResultStore = @import("ResultStore.zig");
const QueryStore = @import("QueryStore.zig");
const Overview = @import("Overview.zig");
const sql_edit = @import("sql_edit.zig");
const Structure = @import("Structure.zig");

const Select = Opaque.Select;
const Sheet = Opaque.Sheet;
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

const SchemaColumn = struct {
    name: []const u8,
    type: []const u8 = "",
    value: i64 = 0,
    default: []const u8 = "",
    is_primary_key: bool = false,
    nullable: bool = true,
};

const Schema = struct {
    toggle: bool = false,
    rows: Vapor.Array(SchemaColumn),
};

pub var schemas: ?std.StringHashMap(Schema) = null;

pub fn init() void {
    Vapor.Page(.{ .route = "/database" }, render, null);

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
        .{ .value = Insert{ .title = "Insert Column", .description = "Add a column, on the structure tab", .icon = .view_stacked, .type = .column }, .label = "Column" },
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
    table.on_select_all = selectionChanged;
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

    Structure.init();
    Structure.on_changed = fetchSchemas;
    Structure.on_created = tableCreated;

    schemas = std.StringHashMap(Schema).init(allocator);
}

var selected_row: ?*DynamicRow = null;
var show_row_options: bool = false;
fn onSelectRow(row: *DynamicRow) void {
    selected_row = row;
    selectionChanged();
}

/// The bar for the picked rows shows while any is picked.
fn selectionChanged() void {
    show_row_options = table.selectedCount() > 0;
    confirm_delete_many = false;
}

fn clearSelection() void {
    table.clearSelection();
    selectionChanged();
}

/// Delete was pressed once for the picked rows, to be pressed again.
var confirm_delete_many = false;

/// The picked rows, gone: one DELETE finding each by its whole primary key.
fn deleteSelected() void {
    if (row_sending) return;
    if (!confirm_delete_many) {
        confirm_delete_many = true;
        return;
    }
    confirm_delete_many = false;
    const arena = Vapor.arena(.frame);
    const schema = (schemas orelse return).get(current_table_name) orelse return;
    var keys: std.ArrayList([]const sql_edit.Pair) = .empty;
    for (rows.items) |*row| {
        if (!table.isSelected(row)) continue;
        var key: std.ArrayList(sql_edit.Pair) = .empty;
        for (schema.rows.items) |col| {
            if (!col.is_primary_key) continue;
            const v = row.get(col.name) orelse return;
            key.append(arena, .{ .column = col.name, .value = arena.dupe(u8, v.toString()) catch return }) catch return;
        }
        if (key.items.len == 0) {
            Toast.err(.{ .title = "No primary key", .description = "Its rows cannot be told apart, so they are not deleted here. The SQL editor can delete them." });
            return;
        }
        keys.append(arena, key.items) catch return;
    }
    if (keys.items.len == 0) return;
    deleting_count = keys.items.len;
    const sql = sql_edit.deleteManyCounted(arena, "public", current_table_name, keys.items) catch return;
    row_sending = true;
    fetch(backend.url("/sql_raw"), .{
        .method = .POST,
        .use_credentials = true,
        .body = sql,
    }).handle(deletedSelected, .{});
}

/// How many rows the last delete of picked rows asked for.
var deleting_count: usize = 0;

fn deletedSelected(result: Vapor.Fetch.Result) void {
    row_sending = false;
    switch (result) {
        .ok => |resp| {
            const Answer = struct { rows: []const []const i64 = &.{} };
            const a = std.json.parseFromSliceLeaky(Answer, Vapor.arena(.frame), resp.body, .{ .ignore_unknown_fields = true }) catch Answer{};
            const gone: usize = if (a.rows.len > 0 and a.rows[0].len > 0) @intCast(@max(a.rows[0][0], 0)) else 0;
            if (gone == deleting_count)
                Toast.success(.{ .title = "Deleted", .description = Vapor.fmtln("{d} row{s} deleted", .{ gone, if (gone == 1) "" else "s" }) })
            else
                Toast.err(.{ .title = "Some had gone", .description = Vapor.fmtln("{d} of {d} deleted; the others were deleted or changed meanwhile", .{ gone, deleting_count }) });
            clearSelection();
            fetchTable(current_table_name);
        },
        .err => |resp| rowWritten(.{ .err = resp }, .delete),
    }
}

/// The selection bar's button: the row last picked, in the row editor,
/// where it can be changed or deleted.
fn editSelectedRow() void {
    if (selected_row) |row| openRow(row);
}

/// Edit Column, from a column's header: its form on the structure tab.
fn onEditColumn(column: DataColumn) void {
    showView(.structure);
    Structure.editColumn(column.name);
}

/// The page shows the table's rows, or its structure.
const View = enum { rows, structure };
var view: View = .rows;

/// A table just made: shown, on the structure tab, once the schema is read
/// again with it.
fn tableCreated(name: []const u8) void {
    current_table_name = Vapor.persist.dupe(name);
    Vapor.lib.store("ryven.current_selected_table", current_table_name);
    row_offset = 0;
    showView(.structure);
    fetchSchemas();
}

fn newTable() void {
    view = .structure;
    Structure.createTable();
}

/// The rows wait for the rows tab: the table measures itself once they
/// are in, and on the structure tab it is not there to measure.
var rows_stale = false;

fn showView(v: View) void {
    view = v;
    switch (v) {
        .structure => Structure.load(current_table_name),
        .rows => if (rows_stale) {
            rows_stale = false;
            fetchTable(current_table_name);
        },
    }
}

fn onSelectInsert(item: *Select(Insert).Item) void {
    switch (item.value.type) {
        .row => openInsert(),
        .column => {
            showView(.structure);
            Structure.addColumn();
        },
    }
}

fn onSelectTable(_: *Opaque.StringSelect, item: *Opaque.StringSelect.Item) void {
    current_table_name = item.value; // ← NEW: remember which table
    Vapor.lib.store("ryven.current_selected_table", current_table_name);
    row_offset = 0;
    fetchTable(item.value);
    if (view == .structure) Structure.load(item.value);
}

fn refresh() void {
    fetchTable(current_table_name);
}

/// The table is read a batch at a time: the backend answers at most this
/// many rows, and the table pages through them here.
const batch_rows = 1000;
/// Where the batch last asked for starts.
var row_offset: usize = 0;
/// Where the batch shown starts: `row_offset`, once its rows are here.
var shown_offset: usize = 0;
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
/// Counts the reads, for `handleResponse` to know the latest one's answer.
var table_reads: u32 = 0;
/// The batch at `row_offset`, in the order Postgres reads the table. One
/// row past the batch is asked for, so the answer says whether more follow.
fn fetchTable(table_name: []const u8) void {
    if (table_name.len == 0) return;
    if (view == .structure) {
        rows_stale = true;
        return;
    }
    table_fetch = fetch(backend.url("/sql_raw"), .{
        .method = .POST,
        .use_credentials = true,
        .body = Vapor.fmtln("select * from {s} limit {d} offset {d}", .{ table_name, batch_rows + 1, row_offset }),
    });
    table_reads +%= 1;
    table_fetch.?.handle(handleResponse, .{table_reads});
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
/// The table read has no rows: its columns show, and a way to add one.
var table_empty = false;

var requesting: bool = false;

/// Kicks off a POST to the SQL endpoint. The response is handled async.
/// Top-level response router.
fn handleResponse(response: Vapor.Fetch.Result, read: u32) void {
    // Answers can come in another order than they were asked for: a second
    // press of "Next 1,000" must not end on the first one's rows.
    if (read != table_reads) return;
    // Asked for on the rows tab, answered on the structure tab: the table
    // would measure an element that is not drawn. Read again on return.
    if (view == .structure) {
        rows_stale = true;
        requesting = false;
        return;
    }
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

    // Free previous result data before populating new data. The table,
    // always drawn (`TableKept`), is given the new columns and rows before
    // this returns: it must never draw rows freed here.
    freeResultData(allocator);

    // Rows went since this batch was chosen: back to the first.
    if (result.rows.len == 0 and row_offset > 0) {
        row_offset = 0;
        table.regenerate(new_columns.items, &.{});
        fetchTable(current_table_name);
        return;
    }
    shown_offset = row_offset;
    if (result.rows.len == 0) {
        for (result.columns) |col| {
            new_columns.append(.{
                .name = allocator.dupe(u8, col.name) catch unreachable,
                .type = col.oid.columnType(),
            }) catch unreachable;
            select_columns.append(new_columns.items[new_columns.items.len - 1].name) catch unreachable;
        }
        // It holds the last table's names, freed above.
        search_select_columns.reset(select_columns.items);
        if (select_columns.items.len > 0) search_select_columns.default(select_columns.items[0]);
        // Hidden behind `EmptyTable`, but drawn: it holds no rows now.
        table.regenerate(new_columns.items, &.{});
        err_response = null;
        table_empty = true;
        return;
    } else {
        err_response = null;
        table_empty = false;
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
    // Read again from nothing: each visit and each change of structure
    // reads the schema, and a column would otherwise show once per read.
    var old = sc.valueIterator();
    while (old.next()) |old_schema| old_schema.rows.deinit();
    sc.clearRetainingCapacity();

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
                            .layout(.left_center)
                            .font(12, 300, null)
                            .end();
                        Text(item.value.description)
                            .layout(.left_center)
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
            .background(if (filtering) .palette(.text_color) else .transparent)
            .edges("divider")
            .border(.sharp(.all(1), .palette(.border_color_light)))
            .textColor(if (filtering) .palette(.background) else .palette(.text_color))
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
        Vapor.TextFmt("Rows {d}–{d}{s}", .{ shown_offset + 1, shown_offset + rows.items.len, if (more_rows) "; more follow" else "" })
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
        ViewTabs();
        if (view == .structure) {
            Structure.render(current_table_name);
        } else {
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
                        .ariaLabel("Download the picked rows as JSON")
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
                    if (!Overview.read_only) {
                        const n = table.selectedCount();
                        RowButton(deleteSelected, .{}, if (confirm_delete_many) "Delete? Press again" else Vapor.fmtln("Delete {d} row{s}", .{ n, if (n == 1) "" else "s" }), .trash, .danger);
                    }
                    RowButton(clearSelection, .{}, "Clear", .x_circle, .plain);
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
            } else if (table_empty and err_response == null) {
                EmptyTable();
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
            }
        }
        // Below the rest, on either tab: see `TableKept`.
        TableKept();
    });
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

const mono = "IBM Plex Sans,monospace";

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
    /// The column's default, as Postgres writes it; empty for none.
    default: []const u8 = "",

    fn changed(f: RowField) bool {
        // A new row's column is given a value, or left to its default.
        if (row_mode == .insert) return f.is_null or f.draft.len > 0;
        if (f.is_null) return f.original != null;
        const o = f.original orelse return true;
        return !std.mem.eql(u8, o, f.draft);
    }

    fn isBoolean(f: RowField) bool {
        return std.mem.eql(u8, f.data_type, "boolean");
    }
};

/// Changing a row that is there, or making one.
const RowMode = enum { edit, insert };
var row_mode: RowMode = .edit;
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

/// The row editor, for a new row of the table shown: each column empty,
/// for its default, until given a value or NULL.
fn openInsert() void {
    const sc = schemas orelse return;
    const schema = sc.get(current_table_name) orelse return;
    _ = row_arena.reset(.retain_capacity);
    const arena = row_arena.allocator();
    row_mode = .insert;
    row_table = arena.dupe(u8, current_table_name) catch return;
    row_key = &.{};
    confirm_delete = false;
    row_sending = false;
    const fields = arena.alloc(RowField, schema.rows.items.len) catch return;
    for (schema.rows.items, fields) |col, *f| f.* = .{
        .column = col.name,
        .data_type = col.type,
        .primary = col.is_primary_key,
        .nullable = col.nullable,
        .original = null,
        .draft = "",
        .is_null = false,
        .default = if (std.mem.eql(u8, col.default, "NULL")) "" else col.default,
    };
    row_fields = fields;
    row_sheet.open();
}

fn openRow(row: *DynamicRow) void {
    row_mode = .edit;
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

const RowWrite = enum { update, delete, insert };

fn saveRow() void {
    const arena = Vapor.arena(.frame);
    const set = changes(arena);
    if (row_sending) return;
    if (row_mode == .insert) {
        const sql = sql_edit.insertCounted(arena, "public", row_table, set) catch return;
        return sendRow(sql, .insert);
    }
    if (set.len == 0) return;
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
            Toast.success(switch (write) {
                .update => .{ .title = "Saved", .description = "The row was changed" },
                .delete => .{ .title = "Deleted", .description = "The row was deleted" },
                .insert => .{ .title = "Inserted", .description = "The row was added" },
            });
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
            Text(Vapor.fmtln("{s} {s}", .{ if (row_mode == .insert) "New row in" else "Row in", row_table })).font(18, 400, .palette(.text_color)).end();
            Text(if (row_mode == .insert) "A column left empty takes its default." else keyText()).fontFamily(mono).font(13, 300, Theme.text_muted).overflowWrap(.anywhere).end();
        });
        // No `return` in here: it would leave before `.children` closes the Stack.
        if (row_mode == .insert) RowFields() else switch (row_read.state) {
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
    if (set.len > 0 or row_mode == .insert) {
        if (if (row_mode == .insert)
            sql_edit.insert(Vapor.arena(.frame), "public", row_table, set)
        else
            sql_edit.update(Vapor.arena(.frame), "public", row_table, set, row_key)) |sql|
            Text(sql)
                .fontFamily(mono)
                .font(12, 400, .palette(.background))
                .background(.palette(.text_color))
                .padding(.xy(12, 10))
                .width(.percent(100))
                .whiteSpace(.pre_wrap)
                .overflowWrap(.anywhere)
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
        if (row_mode == .edit)
            RowButton(deleteRow, .{}, if (confirm_delete) "Delete? Press again" else "Delete row", .trash, .danger)
        else
            Vapor.Box().end();
        Row().spacing(8).children({
            RowButton(closeRow, .{}, "Cancel", .x_circle, .plain);
            if (row_mode == .insert)
                RowButton(saveRow, .{}, if (row_sending) "Inserting…" else "Insert row", .check, .solid)
            else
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
            if (f.changed()) Text(if (row_mode == .insert) "given" else "changed").font(11, 400, .palette(.danger)).end();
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
                    .attribute("placeholder", if (f.is_null) "NULL" else if (row_mode == .insert) (if (std.mem.eql(u8, f.default, "generated")) "generated" else if (f.default.len > 0) Vapor.fmtln("default: {s}", .{f.default}) else "") else "")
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
        Text(label).font(13, 300, null).whiteSpace(.nowrap).end();
    });
}

/// [rows] [structure], and on the structure tab the table and its refresh,
/// as the rows' toolbar has them.
fn ViewTabs() void {
    Row()
        .width(.percent(100))
        .layout(.x_between_center)
        .wrap(.wrap)
        .spacing(16)
        .children({
        Row().spacing(16).children({
            for (std.enums.values(View)) |v| {
                Vapor.Button(showView, .{v})
                    .ariaLabel(@tagName(v))
                    .pointer()
                    .background(.transparent)
                    .padding(.all(0))
                    .children({
                    Text(Vapor.fmtln("[{s}]", .{@tagName(v)}))
                        .fontFamily(mono)
                        .font(15, 300, if (v == view) .palette(.text_color) else Theme.text_secondary)
                        .end();
                });
            }
        });
        Row()
            .layout(.right_center)
            .spacing(16)
            .wrap(.wrap)
            .children({
            if (!Overview.read_only) RowButton(newTable, .{}, "New table", .plus, .plain);
            if (view == .structure) Row()
                .width(.px(320))
                .responsive(.mobile, .{ .size = .w(.grow) })
                .layout(.right_center)
                .spacing(16)
                .children({
                select_table.render();
                Button(Structure.load, .{current_table_name})
                    .ariaLabel("Read the structure again")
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
    });
}

/// The row-insert sheet, as the Insert menu opens it.
fn insertRow() void {
    openInsert();
}

fn openStructure() void {
    showView(.structure);
}

/// A table with no rows: its columns, and the ways to fill or change it.
fn EmptyTable() void {
    Stack()
        .width(.percent(100))
        .spacing(20)
        .padding(.all(24))
        .border(.thin(.palette(.border_color_light)))
        .children({
        Row()
            .width(.percent(100))
            .wrap(.wrap)
            .spacing(8)
            .children({
            for (new_columns.items) |col| {
                Row()
                    .layout(.left_center)
                    .spacing(6)
                    .padding(.xy(10, 6))
                    .border(.thin(.palette(.border_color_light)))
                    .children({
                    Text(col.name).fontFamily(mono).font(13, 400, .palette(.text_color)).end();
                    Text(@tagName(col.type)).fontFamily(mono).font(12, 300, Theme.text_muted).end();
                });
            }
        });
        Text(Vapor.fmtln("No rows in {s} yet.", .{current_table_name})).font(15, 300, .palette(.text_color)).end();
        Row()
            .spacing(8)
            .wrap(.wrap)
            .children({
            if (!Overview.read_only) RowButton(insertRow, .{}, "Insert a row", .plus, .solid);
            RowButton(openStructure, .{}, "Its structure", .diagram_3, .plain);
        });
    });
}

/// Whether the table showed last frame: shown again, it is measured again.
var table_was_shown = false;

/// The table, always drawn, and hidden while something else shows (the
/// structure tab, an empty table's box, the loader, an error). It
/// measures itself on the next layout after its rows change (`regenerate`,
/// `calcBounds`), and a table not drawn would be measured from an element
/// an old frame drew. Hidden, it measures as nothing; shown again, it is
/// measured again.
fn TableKept() void {
    const shown = view == .rows and !requesting and !table_empty and err_response == null;
    if (shown and !table_was_shown) Vapor.onLayout(@TypeOf(table).calcBounds, .{&table});
    table_was_shown = shown;
    // A column, as the page is: the table fills its width.
    Stack()
        .width(.percent(100))
        .hidden(!shown)
        .children({
        table.render();
        if (shown and (row_offset > 0 or more_rows)) Batches();
    });
}
