const std = @import("std");
const Vapor = @import("vapor");
const backend = @import("../backend.zig");
const Deserializer = @import("DeSe_rializer.zig");
const QueryStore = @import("QueryStore.zig");
const SQLEditor = @import("Sqleditorpage.zig");

const Opaque = @import("opaque-ui");
const Icon = Vapor.Icon;
const Box = Vapor.Box;
const Text = Vapor.Text;
const Stack = Vapor.Stack;
const Row = Vapor.Row;
const Button = Vapor.Button;

// ── Types ────────────────────────────────────────────────────────────

const Column = struct {
    name: []const u8,
    type: []const u8 = "",
    value: i64 = 0,
    default: []const u8 = "",
    fn color(self: Column) Vapor.Types.Color {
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
    rows: Vapor.Array(Column),
};

const SchemaDetails = struct {
    rows: Vapor.Array(Column),
};

// ── State ────────────────────────────────────────────────────────────

pub var schemas: ?std.StringHashMap(Schema) = null;
pub var schema_details: ?std.StringHashMap(SchemaDetails) = null;

const ContextMenu = struct {
    visible: bool = false,
    x: f32 = 0,
    y: f32 = 0,
    selected_table: []const u8 = "",
};

var context_menu: ContextMenu = .{};

// ── Lifecycle ────────────────────────────────────────────────────────

pub fn init(allocator: std.mem.Allocator) void {
    schemas = std.StringHashMap(Schema).init(allocator);
    schema_details = std.StringHashMap(SchemaDetails).init(allocator);
}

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
                    const name = Vapor.dupe(val.text, .persist);
                    sc.put(
                        name,
                        Schema{ .rows = Vapor.Array(Column).init(allocator) },
                    ) catch unreachable;
                    SQLEditor.editor.addSuggestion(name, .database, "Database");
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
        }
    }
    schemas = sc;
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

// ── Toggle ───────────────────────────────────────────────────────────

fn toggleSchema(schema: *Schema) void {
    schema.toggle = !schema.toggle;
}

fn openMenu(table_name: []const u8, evt: *Vapor.Event) void {
    evt.preventDefault();
    context_menu.visible = true;
    context_menu.x = evt.pageX();
    context_menu.y = evt.pageY();
    context_menu.selected_table = table_name;
}

fn closeMenu() void {
    context_menu.visible = false;
}

fn placeholderForType(data_type: []const u8) []const u8 {
    if (std.mem.eql(u8, data_type, "integer") or std.mem.eql(u8, data_type, "bigint") or std.mem.eql(u8, data_type, "smallint")) return "0";
    if (std.mem.eql(u8, data_type, "numeric") or std.mem.eql(u8, data_type, "decimal") or std.mem.eql(u8, data_type, "real") or std.mem.eql(u8, data_type, "double precision")) return "0";
    if (std.mem.eql(u8, data_type, "boolean")) return "FALSE";
    if (std.mem.eql(u8, data_type, "json")) return "'{}'::json";
    if (std.mem.eql(u8, data_type, "jsonb")) return "'{}'::jsonb";
    if (std.mem.eql(u8, data_type, "date")) return "CURRENT_DATE";
    if (std.ascii.startsWithIgnoreCase(data_type, "timestamp")) return "NOW()";
    return "''";
}

fn loadSqlIntoEditor(sql: []const u8) void {
    SQLEditor.editor.text = sql;
    SQLEditor.editor.parse();
    QueryStore.updateCurrentSql(sql);
    closeMenu();
}

fn makeSelectSql(table_name: []const u8) []const u8 {
    const sc = schemas orelse return "";
    const schema = sc.get(table_name) orelse return "";
    var out = Vapor.Array(u8).init(Vapor.arena(.frame));
    out.appendSlice("SELECT\n    ") catch unreachable;
    for (schema.rows.items, 0..) |row, i| {
        if (i > 0) out.appendSlice(",\n    ") catch unreachable;
        out.appendSlice(row.name) catch unreachable;
    }
    out.appendSlice("\nFROM ") catch unreachable;
    out.appendSlice(table_name) catch unreachable;
    out.appendSlice(";\n") catch unreachable;
    return out.items;
}

fn makeInsertSql(table_name: []const u8) []const u8 {
    const sc = schemas orelse return "";
    const schema = sc.get(table_name) orelse return "";
    var out = Vapor.Array(u8).init(Vapor.arena(.frame));

    var included_columns: usize = 0;
    for (schema.rows.items) |row| {
        if (row.default.len > 0 and !std.mem.eql(u8, row.default, "NULL")) continue;
        included_columns += 1;
    }

    if (included_columns == 0) {
        out.appendSlice("INSERT INTO ") catch unreachable;
        out.appendSlice(table_name) catch unreachable;
        out.appendSlice(" DEFAULT VALUES;\n") catch unreachable;
        return out.items;
    }

    out.appendSlice("INSERT INTO ") catch unreachable;
    out.appendSlice(table_name) catch unreachable;
    out.appendSlice(" (\n    ") catch unreachable;

    var emitted: usize = 0;
    for (schema.rows.items) |row| {
        if (row.default.len > 0 and !std.mem.eql(u8, row.default, "NULL")) continue;
        if (emitted > 0) out.appendSlice(",\n    ") catch unreachable;
        out.appendSlice(row.name) catch unreachable;
        emitted += 1;
    }

    out.appendSlice("\n)\nVALUES (\n    ") catch unreachable;

    emitted = 0;
    for (schema.rows.items) |row| {
        if (row.default.len > 0 and !std.mem.eql(u8, row.default, "NULL")) continue;
        if (emitted > 0) out.appendSlice(",\n    ") catch unreachable;
        if (std.mem.eql(u8, row.default, "NULL")) {
            out.appendSlice("NULL") catch unreachable;
        } else {
            out.appendSlice(placeholderForType(row.type)) catch unreachable;
        }
        emitted += 1;
    }

    out.appendSlice("\n);\n") catch unreachable;
    return out.items;
}

fn makeUpdateSql(table_name: []const u8) []const u8 {
    const sc = schemas orelse return "";
    const schema = sc.get(table_name) orelse return "";
    var out = Vapor.Array(u8).init(Vapor.arena(.frame));
    out.appendSlice("UPDATE ") catch unreachable;
    out.appendSlice(table_name) catch unreachable;
    out.appendSlice("\nSET\n") catch unreachable;
    for (schema.rows.items, 0..) |row, i| {
        if (i > 0) out.appendSlice(",\n") catch unreachable;
        out.appendSlice("    ") catch unreachable;
        out.appendSlice(row.name) catch unreachable;
        out.appendSlice(" = ") catch unreachable;
        out.appendSlice(placeholderForType(row.type)) catch unreachable;
    }
    out.appendSlice("\nWHERE /* condition */;\n") catch unreachable;
    return out.items;
}

fn makeDeleteSql(table_name: []const u8) []const u8 {
    return Vapor.fmtArena("DELETE FROM {s}\nWHERE /* condition */;\n", .{table_name}, .frame);
}

fn insertSelectAll() void {
    if (context_menu.selected_table.len == 0) return;
    loadSqlIntoEditor(makeSelectSql(context_menu.selected_table));
}

fn insertInsertTemplate() void {
    if (context_menu.selected_table.len == 0) return;
    loadSqlIntoEditor(makeInsertSql(context_menu.selected_table));
}

fn insertUpdateTemplate() void {
    if (context_menu.selected_table.len == 0) return;
    loadSqlIntoEditor(makeUpdateSql(context_menu.selected_table));
}

fn insertDeleteTemplate() void {
    if (context_menu.selected_table.len == 0) return;
    loadSqlIntoEditor(makeDeleteSql(context_menu.selected_table));
}

fn renderContextAction(comptime on_click: anytype, label: []const u8) void {
    Button(on_click, .{})
        .pointer()
        .width(.percent(100))
        .padding(.xy(8, 6))
        .layout(.left_center)
        .hover(.{ .background = .palette(.highlight_color) })
        .children({
        Text(label)
            .fontSize(14)
            .end();
    });
}

// ── Render ───────────────────────────────────────────────────────────

pub fn render() void {
    const sc = schemas orelse return;
    var itr = sc.iterator();
    Stack()
        .width(.percent(100))
        .height(.expand)
        .scroll(.scrollY())
        .pb(32)
        .children({
        while (itr.next()) |entry| {
            const table_name = entry.key_ptr.*;
            const table_schema = entry.value_ptr;
            Stack()
                .width(.percent(100))
                .onEvent(.rightclick, openMenu, .{table_name})
                // .border(if (table_schema.toggle) .simple(.palette(.border_color_light)) else .none)
                // .padding(.horizontal(8))
                .children({
                Box()
                    .layout(.left_center)
                    .spacing(8)
                    .height(.px(32))
                    .children({
                    Text(table_name)
                        .font(16, 300, .palette(.text_color))
                        .end();
                    Vapor.Button(toggleSchema, .{table_schema})
                        .size(.squarePx(24))
                        .pointer()
                        .mt(6)
                        .layout(.center)
                        .children({
                        Icon(if (table_schema.toggle) .eye else .eye_slash)
                            .font(14, 300, .palette(.text_color))
                            .end();
                    });
                });

                if (table_schema.toggle) {
                    for (table_schema.rows.items) |row| {
                        Box()
                            .pl(16)
                            .width(.percent(100))
                            .layout(.left_center)
                            .spacing(8)
                            .items(.{
                            Vapor.TextFmt("{s}:", .{row.name})
                                .font(14, 400, .palette(.text_color)),
                            Text(row.type)
                                .fontStyle(.italic)
                                .font(14, 300, row.color()),
                        });
                    }
                }
            });
        }
        if (context_menu.visible) {
            Button(closeMenu, .{})
                .layout(.top_left)
                .pos(.tl(.px(0), .px(0), .fixed))
                .zIndex(999)
                .background(.transparent)
                .size(.full)
                .children({
                Stack()
                    .shadow(.glow(2, .transparentize(.palette(.text_color), 0.05)))
                    .pos(.tl(.px(context_menu.y + 8), .px(context_menu.x + 8), .fixed))
                    .layout(.top_left)
                    .zIndex(1000)
                    .minWidth(.px(220))
                    .padding(.all(4))
                    .border(.thin(.palette(.text_color)))
                    .background(.palette(.background))
                    .spacing(8)
                    .children({
                    Row()
                        .padding(.xy(8, 6))
                        .items(.{
                        Icon(.table)
                            .fontSize(14),
                        Text(context_menu.selected_table)
                            .font(13, 400, .palette(.text_color)),
                    });
                    renderContextAction(insertSelectAll, "Generate SELECT all fields");
                    renderContextAction(insertInsertTemplate, "Generate INSERT template");
                    renderContextAction(insertUpdateTemplate, "Generate UPDATE template");
                    renderContextAction(insertDeleteTemplate, "Generate DELETE template");
                });
            });
        }
    });
}
