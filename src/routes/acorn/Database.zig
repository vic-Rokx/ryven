const std = @import("std");
const Vapor = @import("vapor");
const Text = Vapor.Text;
const Box = Vapor.Box;
const Stack = Vapor.Stack;
const Center = Vapor.Center;
const Icon = Vapor.Icon;
const Label = Vapor.Label;
const TextFmt = Vapor.TextFmt;
const TextField = Vapor.TextField;
const TextArea = Vapor.TextArea;
const Animation = Vapor.Animation;
const ButtonCtx = Vapor.CtxButton;
const toggleTheme = @import("theme").toggleTheme;
const Dashboard = @import("Dashboard.zig");
const Theme = Dashboard.Theme;
const Opaque = @import("../../components/Opaque.zig");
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
const RyvenButton = @import("../../components/RyvenButton.zig").Button;
const Wrap = @import("../../components/RyvenButton.zig").Wrap;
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
var date_picker: DatePicker = undefined;
var current_table_name: []const u8 = "users"; // default fallback

var filter_columns: Select([]const u8) = undefined;

var popover: PopOver = .{ .trigger = "Popover" };

const InsertType = enum { row, column };

const Insert = struct {
    title: []const u8,
    description: []const u8,
    icon: *const Vapor.IconTokens,
    type: InsertType,
};

var insert_columns: Select(Insert) = undefined;

var select_columns: Vapor.Array([]const u8) = undefined;

var select_table: Opaque.StringSelect = undefined;

pub const ColumnValue = union(enum) {
    field: Field.Value,
    json: *JsonEditor,
    empty: void,
};

var values: Vapor.Array(ColumnValue) = undefined;

/// Local arena for AddRowEditor state (values, json editors, etc.).
/// Cleared every time the editor is opened so we don't leak across uses.
var editor_arena: std.heap.ArenaAllocator = undefined;

pub fn init() void {
    Vapor.Page(.{ .route = "/database" }, render, null);

    editor_arena = std.heap.ArenaAllocator.init(Vapor.arena(.persist));

    current_table_name = Vapor.lib.getStore([]const u8, "ryven.current_selected_table") orelse "users";
    std.log.info("current_table_name: {s}", .{current_table_name});

    search_select_columns = .init("Select Column", &.{});

    search_select_columns.border = .sharp(.tblr(1, 1, 1, 1), .palette(.border_color_light));
    search_select_columns.selected_border = .sharp(.tblr(1, 1, 1, 1), .palette(.tint));
    search_select_columns.shadow = .{ .color = .transparent };
    search_select_columns.height = .px(32);

    search_select_columns.on_select = onSelect;
    search_select_columns.trigger = "Column...";

    insert_columns = .fromItems(&.{
        .{ .value = Insert{ .title = "Insert Row", .description = "Insert a new row", .icon = .view_stacked, .type = .row }, .label = "Insert" },
        .{ .value = Insert{ .title = "Insert Column", .description = "Delete a row", .icon = .view_stacked, .type = .column }, .label = "Delete" },
    });

    insert_columns.height = .px(32);

    insert_columns.border = .sharp(.tblr(1, 1, 1, 1), .palette(.border_color_light));
    insert_columns.selected_border = .sharp(.tblr(1, 1, 1, 1), .palette(.tint));
    insert_columns.shadow = .{ .color = .transparent };

    const allocator = Vapor.arena(.persist);

    // Table setup
    table.init(&.{});
    table.per_page = 16;
    // table.display_mode = .virtual;

    // Dynamic arrays
    new_columns = Vapor.Array(DataColumn).init(allocator);
    rows = Vapor.Array(DynamicRow).init(allocator);
    select_columns = Vapor.Array([]const u8).init(allocator);

    select_table = Opaque.StringSelect.init("Select Table", &.{});
    select_table.border = .sharp(.tblr(1, 1, 1, 1), .palette(.border_color_light));
    select_table.selected_border = .sharp(.tblr(1, 1, 1, 1), .palette(.tint));
    select_table.shadow = .{ .color = .transparent };
    select_table.height = .px(32);
    select_table.on_select = onSelectTable;

    // values array itself uses the editor arena — it gets reset on each open
    values = Vapor.Array(ColumnValue).init(editor_arena.allocator());

    json_editor = JsonEditor.init();

    date_picker.init();
}

fn onSelectInsert(item: *Select(Insert).Item) void {
    // Reset the editor arena — frees all previous values, json editors, etc.
    _ = editor_arena.reset(.retain_capacity);
    const alloc = editor_arena.allocator();

    // Re-init values with the freshly-reset arena
    values = Vapor.Array(ColumnValue).init(alloc);

    for (new_columns.items) |col| {
        switch (col.type) {
            .string => {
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

fn AddRowEditor(_: *Sheet) void {
    Stack()
        .width(.percent(100))
        .height(.percent(100))
        .layout(.top_left)
        .padding(.all(12))
        .scroll(.scroll_y())
        .spacing(8)
        .children({
        for (new_columns.items, 0..) |col, i| {
            Stack()
                .width(.percent(100))
                .layout(.left_center)
                .spacing(8)
                .children({
                Box().spacing(8).children({
                    if (col.primary) Icon(.plugin).fontSize(14).end() else Vapor.Null();
                    Text(col.name).font(14, 300, .palette(.text_color)).end();
                    Text(@tagName(col.type)).font(14, 300, .palette(.tint)).end();
                });
                switch (col.type) {
                    .string => {
                        Field.create(.{ .label = "string", .type = .string, .value = values.items[i].field })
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
                        Box()
                            .pos(.relative)
                            .width(.percent(100))
                            .children({
                            Box()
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
                        Box()
                            .width(.percent(100))
                            .height(.px(256))
                            .children({
                            values.items[i].json.render();
                        });
                    },
                    else => {},
                }
            });
        }
        Stack()
            .size(.expand)
            .layout(.bottom_left)
            .mb(32)
            .children({
            ButtonCtx(submitNewRow, .{})
                .pointer()
                .width(.expand)
                .padding(.xy(8, 4))
                .border(.simple(.palette(.border_color_light)))
                .duration(100)
                .hover(.{
                    .border = .simple(.palette(.tint)),
                })
                .child(
                Text("Submit").font(14, 300, .palette(.text_color)),
            );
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

    // fetch("http://localhost:8080/sql_raw", .{
    //     .method = .POST,
    //     .use_credentials = true,
    //     .body = sql,
    // }).handle(handleInsertResponse);

    sheet.close();
}

fn handleInsertResponse(response: Vapor.Kit.Response) void {
    switch (response) {
        .Ok => {
            std.log.info("Row inserted successfully", .{});
            // Re-fetch the current table to show the new row
            fetchTable(current_table_name);
        },
        .Err => |resp| {
            std.log.err("Insert failed: {s}", .{resp.body});
            handleError(resp);
        },
    }
}
fn onSelectTable(_: *Opaque.StringSelect, item: *Opaque.StringSelect.Item) void {
    requesting = true;
    current_table_name = item.value; // ← NEW: remember which table
    Vapor.lib.store("ryven.current_selected_table", current_table_name);
    fetchTable(item.value);
}

fn fetchTable(table_name: []const u8) void {
    fetch("http://localhost:8080/sql_raw", .{
        .method = .POST,
        .use_credentials = true,
        .body = Vapor.fmtln("select * from {s}", .{table_name}),
    }).handle(handleResponse);
}

// ============================================================================
// DATA FETCHING
// ============================================================================

const fetch = Vapor.Kit.Fetch.fetch;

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
pub fn fetchUsers() void {
    requesting = true;
    fetch("http://localhost:8080/sql_raw", .{
        .method = .POST,
        .use_credentials = true,
        .body = "select * from users",
    }).handle(handleResponse);
}

/// Top-level response router.
fn handleResponse(response: Vapor.Kit.Response) void {
    switch (response) {
        .Ok => |resp| handleSuccess(resp),
        .Err => |resp| handleError(resp),
    }
    requesting = false;
}

/// Parses a backend error body into `ErrResponse`.
fn handleError(resp: Vapor.Kit.ErrResponse) void {
    err_response = Vapor.Kit.Json.parse(ErrResponse, resp.body, .view) catch |err| {
        std.log.err("Failed to parse error response: {any}", .{err});
        return;
    };
}

/// Parses a successful SQL response, rebuilds columns + rows, and refreshes
/// the table widget.
fn handleSuccess(resp: Vapor.Kit.OkResponse) void {
    const allocator = Vapor.arena(.persist);

    var result = Deserializer.QueryResult.fromJson(allocator, resp.body) catch |err| {
        std.log.err("Failed to parse result: {any} {s}", .{ err, resp.body });
        return;
    };
    defer result.deinit(allocator);

    // Free previous result data before populating new data.
    freeResultData(allocator);

    if (result.rows.len == 0) {
        for (result.columns) |col| {
            new_columns.append(.{
                .name = allocator.dupe(u8, col.name) catch unreachable,
                .type = col.oid.columnType(),
            }) catch unreachable;
        }
        table.regenerate(new_columns.items, &.{});
        //         err_response = .{
        //     .message = "No results found",
        //     .code = "200",
        //     .severity = "INFO",
        // };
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
    Vapor.Kit.Fetch.fetch("http://localhost:8080/sql_schemas", .{
        .method = .GET,
        .use_credentials = true,
    }).handle(handleSchemaResponse);
}

fn handleSchemaResponse(response: Vapor.Kit.Response) void {
    switch (response) {
        .Ok => |resp| handleSchemaSuccess(resp),
        .Err => |resp| std.log.err("Failed to fetch schemas: {s} {s} {s}", .{ resp.error_name, resp.message, resp.body }),
    }
}

fn handleSchemaSuccess(resp: Vapor.Kit.OkResponse) void {
    const allocator = Vapor.arena(.persist);

    var result = Deserializer.QueryResult.fromJson(allocator, resp.body) catch |err| {
        std.log.err("Failed to parse result: {any} {s}", .{ err, resp.body });
        return;
    };
    defer result.deinit(allocator);
    var names: Vapor.Array([]const u8) = .init(allocator);
    defer names.deinit();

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
        }
    }
    select_table.reset(names.items);
    select_table.default(current_table_name);
}

// ============================================================================
// DOWNLOAD
// ============================================================================

pub fn downloadJson() void {
    table.download(.json);
}

var selected_column: usize = 0;
fn onSearch(evt: *Vapor.Event) void {
    std.log.info("onSearch", .{});
    table.onSearch(evt.text(), selected_column);
}

fn onSelect(_: *StringSelect, item: *StringSelect.Item) void {
    for (columns, 0..) |column, i| {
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
            ButtonCtx(onSelectInsert, .{item})
                .width(.px(320))
                .hover(.{
                    .background = .palette(.tint),
                    .text_color = .palette(.background),
                })
                .layout(.left_center)
                .children({
                Box()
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
    Box()
        .background(.transparent)
        .children({
        Box()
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
                .border_color = .palette(.tint),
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
    Box()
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
    Box()
        .border(.sharp(.all(1), .palette(.border_color_light)))
        .background(.palette(.background))
        .width(.fit)
        .children({
        Box()
            .width(.percent(100))
            .padding(.xy(12, 8))
            .spacing(8)
            .layout(.left_center)
            .children({
            for (options) |option| {
                Box()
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
    Box()
        .background(.palette(.background))
        .margin(.l(-32))
        .width(.px(400))
        .children({
        Box()
            .width(.percent(100))
            .padding(.xy(12, 8))
            .spacing(8)
            .layout(.left_center)
            .children({
            PopOver.create(.{ .position = .bottom })
                .Trigger(FilterIcon, .{})
                .Component(FilterSelectComponent, .{})
                .end();

            Box().width(.grow).children({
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

/// Mount hook — triggers the initial data fetch when the page loads.
fn mount() void {
    fetchTable(current_table_name);
    fetchSchemas();
}

// ============================================================================
// COMPONENTS
// ============================================================================
pub fn render() void {
    Stack()
        .width(.percent(100))
        .height(.expand)
        .padding(.all(28))
        .scroll(.none())
        .spacing(8)
        .children({
        Box()
            .width(.percent(100))
            .layout(.left_center)
            .spacing(8)
            .children({
            PopOver.create(.{ .position = .bottom_right, .on_trigger = onFilterTrigger })
                .Trigger(FilterBtn, .{})
                .Component(FilterComponent, .{})
                .end();

            Box()
                .width(.percent(30))
                .layout(.left_center)
                .children({
                Field.create(.{ .label = "Search...", .value = .{ .string = &search_query }, .on_change = onSearch })
                    .Component(FieldComp);
            });
            Box()
                .width(.percent(20))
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
            Box()
                .width(.expand)
                .layout(.right_center)
                .children({
                Box()
                    .width(.percent(25))
                    .layout(.right_center)
                    .children({
                    select_table.render();
                });
            });
        });
        if (requesting) {
            Box()
                .layout(.center)
                .width(.expand)
                .height(.expand)
                .children({
                Vapor.Svg(.{ .svg = @embedFile("loader.svg"), .override = true })
                    .size(.px(42))
                    .end();
            });
        } else if (err_response) |err| {
            Box()
                .layout(.center)
                .width(.expand)
                .height(.expand)
                .children({
                Stack()
                    .spacing(8)
                    .width(.percent(40))
                    .height(.px(200))
                    .border(.simple(.palette(.text_color)))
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
        }
    });
    Vapor.Static.HooksCtx(.mounted, mount, .{})({});
    sheet.render();
}
