const std = @import("std");
const ArrayList = std.array_list.Managed;
const ColumnType = @import("../../components/tables/DynamicTable.zig").ColumnType;

/// PostgreSQL OID constants
pub const Oid = enum(i32) {
    bool_ = 16,
    bytea = 17,
    char_ = 18,
    int8 = 20,
    int2 = 21,
    int4 = 23,
    text = 25,
    oid = 26,
    json = 114,
    float4 = 700,
    float8 = 701,
    varchar = 1043,
    timestamp = 1114,
    timestamptz = 1184,
    numeric = 1700,
    uuid = 2950,
    jsonb = 3802,
    _,

    pub fn fromInt(val: i32) Oid {
        return @enumFromInt(val);
    }

    pub fn typeName(self: Oid) []const u8 {
        return switch (self) {
            .bool_ => "boolean",
            .int2 => "smallint",
            .int4 => "integer",
            .int8 => "bigint",
            .float4 => "real",
            .float8 => "double precision",
            .text, .varchar => "text",
            .bytea => "bytea",
            .json => "json",
            .jsonb => "jsonb",
            .uuid => "uuid",
            .timestamp => "timestamp",
            .timestamptz => "timestamptz",
            .numeric => "numeric",
            else => "unknown",
        };
    }

    pub fn columnType(self: Oid) ColumnType {
        return switch (self) {
            .bool_ => .boolean,
            .int2 => .int,
            .int4 => .int,
            .int8 => .int,
            .float4 => .float,
            .float8 => .float,
            .text, .varchar => .string,
            .bytea => .string,
            .json => .json,
            .jsonb => .jsonb,
            .uuid => .uuid,
            .timestamp => .datetime,
            .timestamptz => .datetime,
            .numeric => .string,
            else => .string,
        };
    }
};

/// A dynamic value that can hold any PostgreSQL type
pub const Value = union(enum) {
    null_,
    bool_: bool,
    int2: i16,
    int4: i32,
    int8: i64,
    float4: f32,
    float8: f64,
    text: []const u8,
    bytea: []const u8,
    json: []const u8,
    uuid: []const u8,
    timestamp: i64,
    numeric: []const u8,
    unknown: struct {
        oid: i32,
        data: []const u8,
    },

    // ============ JSON Serialization ============

    pub fn jsonStringify(self: Value, options: std.json.StringifyOptions, writer: anytype) !void {
        _ = options;
        switch (self) {
            .null_ => try writer.writeAll("null"),
            .bool_ => |v| try writer.writeAll(if (v) "true" else "false"),
            .int2 => |v| try writer.print("{}", .{v}),
            .int4 => |v| try writer.print("{}", .{v}),
            .int8 => |v| try writer.print("{}", .{v}),
            .float4 => |v| try writer.print("{d}", .{v}),
            .float8 => |v| try writer.print("{d}", .{v}),
            .text, .numeric => |v| try std.json.stringify(v, .{}, writer),
            .bytea => |v| {
                // Encode as base64 for JSON safety
                try writer.writeByte('"');
                const encoder = std.base64.standard.Encoder;
                const size = encoder.calcSize(v.len);
                var buf: [4096]u8 = undefined;
                if (size <= buf.len) {
                    const encoded = encoder.encode(&buf, v);
                    try writer.writeAll(encoded);
                } else {
                    // Handle larger data - would need allocation
                    try writer.writeAll("<binary>");
                }
                try writer.writeByte('"');
            },
            .json => |v| try writer.writeAll(v), // Already valid JSON
            .uuid => |v| {
                // try writer.writeByte('"');
                // const hex = uuidToHex(v);
                // try writer.writeAll(&hex);
                // try writer.writeByte('"');
                std.json.stringify(v, .{}, writer);
            },
            .timestamp => |v| {
                try writer.writeByte('"');
                try writeTimestamp(writer, v);
                try writer.writeByte('"');
            },
            .unknown => |v| {
                try writer.print("{{\"oid\":{},\"hex\":\"", .{v.oid});
                for (v.data) |byte| {
                    try writer.print("{x:0>2}", .{byte});
                }
                try writer.writeAll("\"}");
            },
        }
    }

    // ============ JSON Deserialization ============

    pub fn fromJson(allocator: std.mem.Allocator, json_value: std.json.Value, type_hint: ?Oid) !Value {
        return switch (json_value) {
            .null => .null_,
            .bool => |v| .{ .bool_ = v },
            .integer => |v| blk: {
                // Use type hint if available, otherwise pick smallest fit
                if (type_hint) |hint| {
                    break :blk switch (hint) {
                        .int2 => .{ .int2 = @intCast(v) },
                        .int4 => .{ .int4 = @intCast(v) },
                        .int8 => .{ .int8 = v },
                        else => .{ .int8 = v },
                    };
                }
                if (v >= std.math.minInt(i16) and v <= std.math.maxInt(i16)) {
                    break :blk .{ .int2 = @intCast(v) };
                } else if (v >= std.math.minInt(i32) and v <= std.math.maxInt(i32)) {
                    break :blk .{ .int4 = @intCast(v) };
                } else {
                    break :blk .{ .int8 = v };
                }
            },
            .float => |v| blk: {
                if (type_hint) |hint| {
                    break :blk switch (hint) {
                        .float4 => .{ .float4 = @floatCast(v) },
                        else => .{ .float8 = v },
                    };
                }
                break :blk .{ .float8 = v };
            },
            .string => |v| blk: {
                if (type_hint) |hint| {
                    break :blk switch (hint) {
                        .uuid => .{ .uuid = try allocator.dupe(u8, v) },
                        .bytea => .{ .bytea = try decodeBase64(allocator, v) },
                        .timestamp, .timestamptz => .{ .timestamp = try parseTimestamp(v) },
                        .numeric => .{ .numeric = try allocator.dupe(u8, v) },
                        .json, .jsonb => .{ .json = try allocator.dupe(u8, v) },
                        else => .{ .text = try allocator.dupe(u8, v) },
                    };
                }
                // Without hint, try to detect
                if (v.len == 36 and isUuidFormat(v)) {
                    break :blk .{ .uuid = try allocator.dupe(u8, v) };
                }
                break :blk .{ .text = try allocator.dupe(u8, v) };
            },
            .object => |obj| blk: {
                // Check if it's our "unknown" format
                if (obj.get("oid")) |oid_val| {
                    if (obj.get("hex")) |hex_val| {
                        const oid: i32 = @intCast(oid_val.integer);
                        const hex = hex_val.string;
                        const data = try decodeHex(allocator, hex);
                        break :blk .{ .unknown = .{ .oid = oid, .data = data } };
                    }
                }
                // Otherwise treat as JSON object
                // var str = ArrayList(u8).init(allocator);
                var writer = std.Io.Writer.Allocating.init(allocator);
                try std.json.Stringify.value(json_value, .{}, &writer.writer);
                break :blk .{ .json = try writer.toOwnedSlice() };
            },
            .array => blk: {
                // Treat arrays as JSON
                var writer = std.Io.Writer.Allocating.init(allocator);
                try std.json.Stringify.value(json_value, .{}, &writer.writer);
                break :blk .{ .json = try writer.toOwnedSlice() };
            },
            .number_string => |v| .{ .numeric = try allocator.dupe(u8, v) },
        };
    }

    /// Free any allocated memory in this value
    pub fn deinit(self: *Value, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .text, .bytea, .json, .numeric => |v| allocator.free(v),
            .unknown => |v| allocator.free(v.data),
            else => {},
        }
    }
};

/// Column metadata
pub const Column = struct {
    name: []const u8,
    oid: Oid,

    pub fn jsonStringify(self: Column, options: std.json.StringifyOptions, writer: anytype) !void {
        _ = options;
        try writer.print("{{\"name\":\"{s}\",\"type\":\"{s}\",\"oid\":{}}}", .{
            self.name,
            self.oid.typeName(),
            @intFromEnum(self.oid),
        });
    }
};

/// Complete query result - can be serialized/deserialized
pub const QueryResult = struct {
    columns: []Column,
    rows: [][]Value,
    affected_rows: ?usize = null,
    error_message: ?[]const u8 = null,

    // ============ Serialization to JSON ============

    pub fn toJson(self: QueryResult, allocator: std.mem.Allocator) ![]u8 {
        var list = ArrayList(u8).init(allocator);
        errdefer list.deinit();

        try std.json.stringify(self, .{}, list.writer());
        return list.toOwnedSlice();
    }

    pub fn jsonStringify(self: QueryResult, options: std.json.StringifyOptions, writer: anytype) !void {
        try writer.writeAll("{");

        // Columns
        try writer.writeAll("\"columns\":[");
        for (self.columns, 0..) |col, i| {
            if (i > 0) try writer.writeByte(',');
            try col.jsonStringify(options, writer);
        }
        try writer.writeAll("],");

        // Rows
        try writer.writeAll("\"rows\":[");
        for (self.rows, 0..) |row, i| {
            if (i > 0) try writer.writeByte(',');
            try writer.writeByte('[');
            for (row, 0..) |val, j| {
                if (j > 0) try writer.writeByte(',');
                try val.jsonStringify(options, writer);
            }
            try writer.writeByte(']');
        }
        try writer.writeByte(']');

        // Optional fields
        if (self.affected_rows) |n| {
            try writer.print(",\"affected_rows\":{}", .{n});
        }
        if (self.error_message) |msg| {
            try writer.writeAll(",\"error\":");
            try std.json.stringify(msg, .{}, writer);
        }

        try writer.writeByte('}');
    }

    // ============ Deserialization from JSON ============

    pub fn fromJson(allocator: std.mem.Allocator, json_str: []const u8) !QueryResult {
        const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json_str, .{});
        defer parsed.deinit();

        return fromJsonValue(allocator, parsed.value);
    }

    pub fn fromJsonValue(allocator: std.mem.Allocator, root: std.json.Value) !QueryResult {
        const obj = root.object;

        // Parse columns
        const cols_json = obj.get("columns").?.array;
        var columns = try allocator.alloc(Column, cols_json.items.len);
        var oids = try allocator.alloc(Oid, cols_json.items.len);
        defer allocator.free(oids);

        for (cols_json.items, 0..) |col_val, i| {
            const col_obj = col_val.object;
            columns[i] = .{
                .name = try allocator.dupe(u8, col_obj.get("name").?.string),
                .oid = Oid.fromInt(@intCast(col_obj.get("oid").?.integer)),
            };
            oids[i] = columns[i].oid;
        }

        // Parse rows
        const rows_json = obj.get("rows").?.array;
        var rows = try allocator.alloc([]Value, rows_json.items.len);

        for (rows_json.items, 0..) |row_val, row_idx| {
            const vals_json = row_val.array;
            rows[row_idx] = try allocator.alloc(Value, vals_json.items.len);

            for (vals_json.items, 0..) |val, col_idx| {
                const type_hint = if (col_idx < oids.len) oids[col_idx] else null;
                rows[row_idx][col_idx] = try Value.fromJson(allocator, val, type_hint);
            }
        }

        // Parse optional fields
        const affected = if (obj.get("affected_rows")) |v| @as(?usize, @intCast(v.integer)) else null;
        const err_msg = if (obj.get("error")) |v| try allocator.dupe(u8, v.string) else null;

        return .{
            .columns = columns,
            .rows = rows,
            .affected_rows = affected,
            .error_message = err_msg,
        };
    }

    pub fn deinit(self: *QueryResult, allocator: std.mem.Allocator) void {
        for (self.columns) |col| {
            allocator.free(col.name);
        }
        allocator.free(self.columns);

        for (self.rows) |row| {
            for (row) |*val| {
                val.deinit(allocator);
            }
            allocator.free(row);
        }
        allocator.free(self.rows);

        if (self.error_message) |msg| allocator.free(msg);
    }
};

// ============ Helper Functions ============

fn uuidToHex(bytes: [16]u8) [36]u8 {
    var result: [36]u8 = undefined;
    const hex = "0123456789abcdef";
    var out_idx: usize = 0;
    for (bytes, 0..) |byte, i| {
        if (i == 4 or i == 6 or i == 8 or i == 10) {
            result[out_idx] = '-';
            out_idx += 1;
        }
        result[out_idx] = hex[byte >> 4];
        result[out_idx + 1] = hex[byte & 0x0f];
        out_idx += 2;
    }
    return result;
}

fn parseUuid(str: []const u8) ![16]u8 {
    if (str.len != 36) return error.InvalidUuid;

    var result: [16]u8 = undefined;
    var byte_idx: usize = 0;
    var i: usize = 0;

    while (i < 36) : (i += 1) {
        if (str[i] == '-') continue;

        const high = try hexDigit(str[i]);
        const low = try hexDigit(str[i + 1]);
        result[byte_idx] = (high << 4) | low;
        byte_idx += 1;
        i += 1;
    }

    return result;
}

fn hexDigit(c: u8) !u6 {
    return switch (c) {
        '0'...'9' => @intCast(c - '0'),
        'a'...'f' => @intCast(c - 'a' + 10),
        'A'...'F' => @intCast(c - 'A' + 10),
        else => error.InvalidHex,
    };
}

fn isUuidFormat(s: []const u8) bool {
    if (s.len != 36) return false;
    for (s, 0..) |c, i| {
        if (i == 8 or i == 13 or i == 18 or i == 23) {
            if (c != '-') return false;
        } else {
            if (!std.ascii.isHex(c)) return false;
        }
    }
    return true;
}

fn decodeBase64(allocator: std.mem.Allocator, encoded: []const u8) ![]u8 {
    const decoder = std.base64.standard.Decoder;
    const size = try decoder.calcSizeForSlice(encoded);
    const buf = try allocator.alloc(u8, size);
    try decoder.decode(buf, encoded);
    return buf;
}

fn decodeHex(allocator: std.mem.Allocator, hex: []const u8) ![]u8 {
    if (hex.len % 2 != 0) return error.InvalidHex;
    const buf = try allocator.alloc(u8, hex.len / 2);
    for (0..buf.len) |i| {
        buf[i] = (try hexDigit(hex[i * 2])) << 4 | try hexDigit(hex[i * 2 + 1]);
    }
    return buf;
}

fn writeTimestamp(writer: anytype, micros: i64) !void {
    // PostgreSQL epoch is 2000-01-01, Unix is 1970-01-01
    const pg_epoch_offset: i64 = 946684800 * 1_000_000; // in microseconds
    const unix_micros = micros + pg_epoch_offset;

    const secs = @divFloor(unix_micros, 1_000_000);
    const epoch_secs: u64 = @intCast(secs);

    const es = std.time.epoch.EpochSeconds{ .secs = epoch_secs };
    const day = es.getEpochDay();
    const yd = day.calculateYearDay();
    const md = yd.calculateMonthDay();
    const ds = es.getDaySeconds();

    try writer.print("{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{
        yd.year,
        @intFromEnum(md.month) + 1,
        md.day_index + 1,
        ds.getHoursIntoDay(),
        ds.getMinutesIntoHour(),
        ds.getSecondsIntoMinute(),
    });
}

fn parseTimestamp(str: []const u8) !i64 {
    return std.fmt.parseInt(i64, str, 10);
    // Simple ISO 8601 parser: "2024-01-15T10:30:00Z"
    // if (str.len < 19) return error.InvalidTimestamp;
    //
    // const year = try std.fmt.parseInt(i32, str[0..4], 10);
    // const month = try std.fmt.parseInt(u4, str[5..7], 10);
    // const day = try std.fmt.parseInt(u5, str[8..10], 10);
    // const hour = try std.fmt.parseInt(u5, str[11..13], 10);
    // const minute = try std.fmt.parseInt(u6, str[14..16], 10);
    // const second = try std.fmt.parseInt(u6, str[17..19], 10);
    //
    // // Convert to Unix timestamp then to PG timestamp
    // const epoch_day = std.time.epoch.YearAndDay{
    //     .year = @intCast(year),
    //     .day = dayOfYear(year, month, day),
    // };
    // _ = epoch_day;
    //
    // // Simplified calculation
    // const days_since_unix: i64 = daysFromDate(year, month, day);
    // const secs = days_since_unix * 86400 + @as(i64, hour) * 3600 + @as(i64, minute) * 60 + second;
    //
    // // Convert to PG epoch (microseconds since 2000-01-01)
    // const pg_epoch_offset: i64 = 946684800;
    // return (secs - pg_epoch_offset) * 1_000_000;
}

fn dayOfYear(year: i32, month: u4, day: u5) u9 {
    const days_before = [_]u16{ 0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334 };
    var result: u16 = days_before[month - 1] + day - 1;
    if (month > 2 and isLeapYear(year)) result += 1;
    return @intCast(result);
}

fn isLeapYear(year: i32) bool {
    return (@mod(year, 4) == 0 and @mod(year, 100) != 0) or @mod(year, 400) == 0;
}

fn daysFromDate(year: i32, month: u4, day: u5) i64 {
    // Days since Unix epoch (1970-01-01)
    var y = @as(i64, year);
    var m = @as(i64, month);
    const d = @as(i64, day);

    if (m <= 2) {
        y -= 1;
        m += 12;
    }

    const era = @divFloor(y, 400);
    const yoe = @mod(y, 400);
    const doy = @divFloor(153 * (m - 3) + 2, 5) + d - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;

    return era * 146097 + doe - 719468;
}

// ============ Usage Example ============

test "round-trip serialization" {
    const allocator = std.testing.allocator;

    // Create a result
    var original = QueryResult{
        .columns = &[_]Column{
            .{ .name = "id", .oid = .int4 },
            .{ .name = "name", .oid = .text },
            .{ .name = "active", .oid = .bool_ },
        },
        .rows = &[_][]Value{
            &[_]Value{ .{ .int4 = 1 }, .{ .text = "Alice" }, .{ .bool_ = true } },
            &[_]Value{ .{ .int4 = 2 }, .{ .text = "Bob" }, .{ .bool_ = false } },
        },
        .affected_rows = 2,
    };

    // Serialize to JSON
    const json = try original.toJson(allocator);
    defer allocator.free(json);

    std.debug.print("JSON: {s}\n", .{json});

    // Deserialize back
    var restored = try QueryResult.fromJson(allocator, json);
    defer restored.deinit(allocator);

    // Verify
    try std.testing.expectEqual(original.columns.len, restored.columns.len);
    try std.testing.expectEqual(original.rows.len, restored.rows.len);
}
