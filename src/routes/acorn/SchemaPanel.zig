const std = @import("std");
const Vapor = @import("vapor");
const Deserializer = @import("DeSe_rializer.zig");

const Opaque = @import("../../components/Opaque.zig");
const Icon = Vapor.Icon;
const Box = Vapor.Box;
const Text = Vapor.Text;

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

// ── Lifecycle ────────────────────────────────────────────────────────

pub fn init(allocator: std.mem.Allocator) void {
    schemas = std.StringHashMap(Schema).init(allocator);
    schema_details = std.StringHashMap(SchemaDetails).init(allocator);
}

pub fn fetchSchemas() void {
    Vapor.Kit.Fetch.fetch("http://localhost:8080/sql_schemas", .{
        .method = .GET,
        .use_credentials = true,
    }).handle(handleResponse);
}

fn handleResponse(response: Vapor.Kit.Response) void {
    switch (response) {
        .Ok => |resp| handleSuccess(resp),
        .Err => |resp| std.log.err("Failed to fetch schemas: {s} {s} {s}", .{ resp.error_name, resp.message, resp.body }),
    }
}

fn handleSuccess(resp: Vapor.Kit.OkResponse) void {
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
}

pub fn fetchScehmasDetails() void {
    Vapor.Kit.Fetch.fetch("http://localhost:8080/dashboard/overview", .{
        .method = .GET,
        .use_credentials = true,
    }).handle(handleDetailsResponse);
}

fn handleDetailsResponse(response: Vapor.Kit.Response) void {
    switch (response) {
        .Ok => |resp| handleDetailsSuccess(resp),
        .Err => |resp| std.log.err("Failjd to Detailed Schemas schemas: {s} {s}", .{ resp.error_name, resp.message }),
    }
}

fn handleDetailsSuccess(resp: Vapor.Kit.OkResponse) void {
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

// ── Render ───────────────────────────────────────────────────────────

pub fn render() void {
    const sc = schemas orelse return;
    var itr = sc.iterator();
    while (itr.next()) |entry| {
        const table_name = entry.key_ptr.*;
        const table_schema = entry.value_ptr;

        Box()
            .layout(.left_center)
            .spacing(8)
            .height(.px(32))
            .children({
            Text(table_name)
                .font(16, 300, .palette(.text_color))
                .end();
            Vapor.ButtonCtx(toggleSchema, .{table_schema})
                .size(.square_px(24))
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
                    .children({
                    Vapor.TextFmt("{s}:", .{row.name})
                        .font(14, 300, .palette(.text_color))
                        .end();
                    Text(row.type)
                        .font(14, 300, .palette(.text_color))
                        .end();
                });
            }
        }
    }
}
