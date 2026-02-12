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

pub var schemas: std.StringHashMap(Schema) = undefined;
pub var schema_details: std.StringHashMap(SchemaDetails) = undefined;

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
        .Err => |resp| std.log.err("Failed to fetch schemas: {any}", .{resp}),
    }
}

fn handleSuccess(resp: anytype) void {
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
                schema = schemas.getPtr(val.text) orelse blk: {
                    schemas.put(
                        Vapor.dupe(val.text, .persist),
                        Schema{ .rows = Vapor.Array(Column).init(allocator) },
                    ) catch unreachable;
                    break :blk schemas.getPtr(val.text) orelse unreachable;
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
        .Err => |resp| std.log.err("Failed to fetch schemas: {any}", .{resp}),
    }
}

fn handleDetailsSuccess(resp: anytype) void {
    const allocator = Vapor.arena(.persist);

    var result = Deserializer.QueryResult.fromJson(allocator, resp.body) catch |err| {
        std.log.err("Failed to parse result: {any} {s}", .{ err, resp.body });
        return;
    };
    defer result.deinit(allocator);
    std.log.info("result {s}", .{resp.body});

    var schema: *SchemaDetails = undefined;
    for (result.rows) |row| {
        for (row, 0..) |val, col_idx| {
            const col_name = result.columns[col_idx].name;
            if (std.mem.eql(u8, col_name, "table_name")) {
                schema = schema_details.getPtr(val.text) orelse blk: {
                    schema_details.put(
                        Vapor.dupe(val.text, .persist),
                        SchemaDetails{ .rows = Vapor.Array(Column).init(allocator) },
                    ) catch unreachable;
                    break :blk schema_details.getPtr(val.text) orelse unreachable;
                };
                continue;
            }
            if (std.mem.eql(u8, col_name, "estimated_row_count") or std.mem.eql(u8, col_name, "total_size") or std.mem.eql(u8, col_name, "index_size") or std.mem.eql(u8, col_name, "table_size") or std.mem.eql(u8, col_name, "column_count")) {
                std.log.info("col_name {s} {d}", .{ col_name, val.int8 });
                schema.rows.append(.{
                    .name = Vapor.dupe(col_name, .persist),
                    .type = "bigint",
                    .value = val.int8,
                }) catch unreachable;
            }
            // if (std.mem.eql(u8, col_name, "data_type")) {
            //     schema.rows.items[schema.rows.items.len - 1].type = Vapor.dupe(val.text, .persist);
            // }
            // if (std.mem.eql(u8, col_name, "estimated_row_count")) {
            //     schema.rows.items[schema.rows.items.len - 1].default = Vapor.dupe(val.text, .persist);
            // }
        }
    }
}

// ── Toggle ───────────────────────────────────────────────────────────

fn toggleSchema(schema: *Schema) void {
    schema.toggle = !schema.toggle;
}

// ── Render ───────────────────────────────────────────────────────────

pub fn render() void {
    var itr = schemas.iterator();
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
