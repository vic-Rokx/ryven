const std = @import("std");
const ArrayList = std.array_list.Managed;
const Opaque = @import("opaque-ui");
const ColumnType = Opaque.ColumnType;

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
    interval = 1186,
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
            .interval => "interval",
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
            .interval => .interval,
            else => .string,
        };
    }
};

pub const Interval = struct {
    microseconds: i64,
    days: i32,
    months: i32,

    /// Convert to total microseconds (approximate: assumes 30 days/month)
    pub fn toMicroseconds(self: Interval) i64 {
        const month_us: i64 = @as(i64, self.months) * 30 * 24 * 3600 * 1_000_000;
        const day_us: i64 = @as(i64, self.days) * 24 * 3600 * 1_000_000;
        return month_us + day_us + self.microseconds;
    }

    /// Convert to total seconds (approximate for months/days)
    pub fn toSeconds(self: Interval) f64 {
        return @as(f64, @floatFromInt(self.toMicroseconds())) / 1_000_000.0;
    }

    /// Parse from PostgreSQL binary wire format (16 bytes, big-endian)
    /// Wire format: i64 microseconds | i32 days | i32 months
    pub fn fromBytes(data: []const u8) ?Interval {
        if (data.len < 16) return null;
        return .{
            .microseconds = @bitCast(std.mem.readInt(u64, data[0..8], .big)),
            .days = @bitCast(std.mem.readInt(u32, data[8..12], .big)),
            .months = @bitCast(std.mem.readInt(u32, data[12..16], .big)),
        };
    }

    /// Parse from ISO 8601 duration string (e.g. "P1Y2M3DT4H5M6S", "P1DT2H30M", "PT0S")
    /// Also handles PostgreSQL text format (e.g. "1 year 2 mons 3 days 04:05:06")
    pub fn fromIso8601(str: []const u8) ?Interval {
        if (str.len == 0) return null;

        // Check if it's ISO 8601 (starts with 'P')
        if (str[0] == 'P') {
            return parseIso8601(str);
        }

        // Try PostgreSQL text format as fallback
        return parsePgText(str);
    }

    fn parseIso8601(str: []const u8) ?Interval {
        if (str.len < 2 or str[0] != 'P') return null;

        var months: i32 = 0;
        var days: i32 = 0;
        var microseconds: i64 = 0;
        var in_time = false;
        var negative_time = false;

        var i: usize = 1; // skip 'P'
        while (i < str.len) {
            if (str[i] == 'T') {
                in_time = true;
                i += 1;
                // Check for negative time part (our serializer emits "T-")
                if (i < str.len and str[i] == '-') {
                    negative_time = true;
                    i += 1;
                }
                continue;
            }

            // Parse number (may contain decimal point)
            const num_start = i;
            var has_decimal = false;
            while (i < str.len and (std.ascii.isDigit(str[i]) or str[i] == '.')) {
                if (str[i] == '.') has_decimal = true;
                i += 1;
            }

            if (i >= str.len or i == num_start) return null;

            const designator = str[i];
            i += 1;

            if (has_decimal) {
                // Parse as float for fractional seconds
                const num = std.fmt.parseFloat(f64, str[num_start .. i - 1]) catch return null;
                if (designator == 'S' and in_time) {
                    microseconds += @intFromFloat(num * 1_000_000.0);
                } else {
                    // Fractional values only really make sense for seconds
                    return null;
                }
            } else {
                const num = std.fmt.parseInt(i64, str[num_start .. i - 1], 10) catch return null;

                if (in_time) {
                    switch (designator) {
                        'H' => microseconds += num * 3_600_000_000,
                        'M' => microseconds += num * 60_000_000,
                        'S' => microseconds += num * 1_000_000,
                        else => return null,
                    }
                } else {
                    switch (designator) {
                        'Y' => months += @intCast(num * 12),
                        'M' => months += @intCast(num),
                        'W' => days += @intCast(num * 7),
                        'D' => days += @intCast(num),
                        else => return null,
                    }
                }
            }
        }

        if (negative_time) microseconds = -microseconds;

        return .{
            .microseconds = microseconds,
            .days = days,
            .months = months,
        };
    }

    /// Parse PostgreSQL verbose text format: "1 year 2 mons 3 days 04:05:06" or "00:30:00"
    fn parsePgText(str: []const u8) ?Interval {
        var months: i32 = 0;
        var days: i32 = 0;
        var microseconds: i64 = 0;
        var negative = false;

        var i: usize = 0;
        while (i < str.len) {
            // Skip whitespace
            while (i < str.len and str[i] == ' ') i += 1;
            if (i >= str.len) break;

            // Check for negative sign
            if (str[i] == '-') {
                negative = true;
                i += 1;
                continue;
            }

            // Check if this looks like a time component (HH:MM:SS)
            if (std.ascii.isDigit(str[i]) and looksLikeTime(str[i..])) {
                microseconds += parseTimeComponent(str[i..]) orelse return null;
                if (negative) {
                    microseconds = -microseconds;
                    negative = false;
                }
                break; // time is always last
            }

            // Parse number
            const num_start = i;
            while (i < str.len and (std.ascii.isDigit(str[i]) or str[i] == '.')) i += 1;
            if (i == num_start) {
                // Skip unknown characters
                i += 1;
                continue;
            }

            const num = std.fmt.parseInt(i32, str[num_start..i], 10) catch return null;
            const signed_num = if (negative) -num else num;
            negative = false;

            // Skip whitespace before unit
            while (i < str.len and str[i] == ' ') i += 1;

            // Parse unit
            if (i < str.len and std.ascii.isAlphabetic(str[i])) {
                const unit_start = i;
                while (i < str.len and std.ascii.isAlphabetic(str[i])) i += 1;
                const unit = str[unit_start..i];

                if (startsWith(unit, "year")) {
                    months += signed_num * 12;
                } else if (startsWith(unit, "mon")) {
                    months += signed_num;
                } else if (startsWith(unit, "day")) {
                    days += signed_num;
                } else if (startsWith(unit, "hour") or startsWith(unit, "hr")) {
                    microseconds += @as(i64, signed_num) * 3_600_000_000;
                } else if (startsWith(unit, "min")) {
                    microseconds += @as(i64, signed_num) * 60_000_000;
                } else if (startsWith(unit, "sec")) {
                    microseconds += @as(i64, signed_num) * 1_000_000;
                }
            }
        }

        return .{
            .microseconds = microseconds,
            .days = days,
            .months = months,
        };
    }

    fn looksLikeTime(str: []const u8) bool {
        // Check for pattern: digits, colon, digits
        var i: usize = 0;
        while (i < str.len and std.ascii.isDigit(str[i])) i += 1;
        if (i >= str.len or str[i] != ':') return false;
        return true;
    }

    /// Parse "HH:MM:SS" or "HH:MM:SS.ffffff" into microseconds
    fn parseTimeComponent(str: []const u8) ?i64 {
        var parts: [3][]const u8 = undefined;
        var part_count: usize = 0;
        var start: usize = 0;

        // Split on ':'
        for (str, 0..) |c, idx| {
            if (c == ':') {
                if (part_count >= 3) return null;
                parts[part_count] = str[start..idx];
                part_count += 1;
                start = idx + 1;
            } else if (!std.ascii.isDigit(c) and c != '.') {
                break;
            }
        }
        // Last part (up to end or non-digit/dot)
        var end = start;
        while (end < str.len and (std.ascii.isDigit(str[end]) or str[end] == '.')) end += 1;
        if (part_count < 3) {
            parts[part_count] = str[start..end];
            part_count += 1;
        }

        if (part_count < 2) return null;

        const hours = std.fmt.parseInt(i64, parts[0], 10) catch return null;
        const mins = std.fmt.parseInt(i64, parts[1], 10) catch return null;

        var secs: i64 = 0;
        var frac_us: i64 = 0;

        if (part_count >= 3) {
            // Check for decimal in seconds
            if (std.mem.indexOfScalar(u8, parts[2], '.')) |dot_pos| {
                secs = std.fmt.parseInt(i64, parts[2][0..dot_pos], 10) catch return null;
                const frac_str = parts[2][dot_pos + 1 ..];
                const frac = std.fmt.parseInt(i64, frac_str, 10) catch return null;
                // Scale to microseconds (6 digits)
                const digits = frac_str.len;
                if (digits <= 6) {
                    var scale: i64 = 1;
                    for (0..(6 - digits)) |_| scale *= 10;
                    frac_us = frac * scale;
                } else {
                    // Truncate to microseconds
                    var scale: i64 = 1;
                    for (0..(digits - 6)) |_| scale *= 10;
                    frac_us = @divTrunc(frac, scale);
                }
            } else {
                secs = std.fmt.parseInt(i64, parts[2], 10) catch return null;
            }
        }

        return hours * 3_600_000_000 + mins * 60_000_000 + secs * 1_000_000 + frac_us;
    }

    fn startsWith(str: []const u8, prefix: []const u8) bool {
        return std.mem.startsWith(u8, str, prefix);
    }

    /// Format as ISO 8601 duration string (e.g. "P1Y2M3DT4H5M6S")
    pub fn toIso8601(self: Interval, buf: []u8) []const u8 {
        var fixed: std.Io.Writer = .fixed(buf);
        const writer = &fixed;

        writer.writeByte('P') catch return "";

        const years = @divTrunc(self.months, 12);
        const rem_months = @mod(self.months, 12);

        if (years != 0) writer.print("{}Y", .{years}) catch return "";
        if (rem_months != 0) writer.print("{}M", .{rem_months}) catch return "";
        if (self.days != 0) writer.print("{}D", .{self.days}) catch return "";

        const total_us = if (self.microseconds < 0) -self.microseconds else self.microseconds;
        const hours = @divTrunc(total_us, 3_600_000_000);
        const mins = @divTrunc(@mod(total_us, 3_600_000_000), 60_000_000);
        const secs = @divTrunc(@mod(total_us, 60_000_000), 1_000_000);
        const frac_us = @mod(total_us, 1_000_000);

        if (hours != 0 or mins != 0 or secs != 0 or frac_us != 0) {
            writer.writeByte('T') catch return "";
            if (self.microseconds < 0) writer.writeByte('-') catch return "";
            if (hours != 0) writer.print("{}H", .{hours}) catch return "";
            if (mins != 0) writer.print("{}M", .{mins}) catch return "";
            if (secs != 0 or frac_us != 0) {
                if (frac_us != 0) {
                    writer.print("{}.{:0>6}S", .{ secs, frac_us }) catch return "";
                } else {
                    writer.print("{}S", .{secs}) catch return "";
                }
            }
        }

        // Handle zero interval
        if (fixed.end == 1) writer.writeAll("T0S") catch return "";

        return buf[0..fixed.end];
    }

    /// Format as human-readable PostgreSQL style string
    pub fn toPgText(self: Interval, buf: []u8) []const u8 {
        var fixed: std.Io.Writer = .fixed(buf);
        const writer = &fixed;
        var need_space = false;

        const years = @divTrunc(self.months, 12);
        const rem_months = @mod(self.months, 12);

        if (years != 0) {
            writer.print("{} year{s}", .{ years, if (@as(i32, if (years < 0) -years else years) != 1) "s" else "" }) catch return "";
            need_space = true;
        }
        if (rem_months != 0) {
            if (need_space) writer.writeByte(' ') catch return "";
            writer.print("{} mon{s}", .{ rem_months, if (@as(i32, if (rem_months < 0) -rem_months else rem_months) != 1) "s" else "" }) catch return "";
            need_space = true;
        }
        if (self.days != 0) {
            if (need_space) writer.writeByte(' ') catch return "";
            writer.print("{} day{s}", .{ self.days, if (@as(i32, if (self.days < 0) -self.days else self.days) != 1) "s" else "" }) catch return "";
            need_space = true;
        }

        if (self.microseconds != 0 or !need_space) {
            if (need_space) writer.writeByte(' ') catch return "";

            const neg = self.microseconds < 0;
            const total_us: i64 = if (neg) -self.microseconds else self.microseconds;
            const hours = @divTrunc(total_us, 3_600_000_000);
            const mins = @divTrunc(@mod(total_us, 3_600_000_000), 60_000_000);
            const secs = @divTrunc(@mod(total_us, 60_000_000), 1_000_000);

            if (neg) writer.writeByte('-') catch return "";
            writer.print("{d:0>2}:{d:0>2}:{d:0>2}", .{
                @as(u64, @intCast(hours)),
                @as(u64, @intCast(mins)),
                @as(u64, @intCast(secs)),
            }) catch return "";
        }

        return buf[0..fixed.end];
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
    interval: Interval,

    // ============ JSON Serialization ============

    /// Writes the value as JSON.
    pub fn writeJson(self: Value, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (self) {
            .null_ => try writer.writeAll("null"),
            .bool_ => |v| try writer.writeAll(if (v) "true" else "false"),
            .int2 => |v| try writer.print("{}", .{v}),
            .int4 => |v| try writer.print("{}", .{v}),
            .int8 => |v| try writer.print("{}", .{v}),
            .float4 => |v| try writer.print("{d}", .{v}),
            .float8 => |v| try writer.print("{d}", .{v}),
            .text, .numeric => |v| try std.json.Stringify.value(v, .{}, writer),
            .bytea => |v| {
                try writer.writeByte('"');
                const encoder = std.base64.standard.Encoder;
                const size = encoder.calcSize(v.len);
                var buf: [4096]u8 = undefined;
                if (size <= buf.len) {
                    const encoded = encoder.encode(&buf, v);
                    try writer.writeAll(encoded);
                } else {
                    try writer.writeAll("<binary>");
                }
                try writer.writeByte('"');
            },
            .json => |v| try writer.writeAll(v),
            .uuid => |v| {
                try std.json.Stringify.value(v, .{}, writer);
            },
            .timestamp => |v| {
                try writer.writeByte('"');
                try writeTimestamp(writer, v);
                try writer.writeByte('"');
            },
            .interval => |v| {
                var buf: [128]u8 = undefined;
                const iso = v.toIso8601(&buf);
                try writer.writeByte('"');
                _ = try writer.write(iso);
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
                        // Unix seconds; `infinity` and BC dates stay text.
                        .timestamp, .timestamptz => if (parseTimestamp(v)) |seconds|
                            .{ .timestamp = seconds }
                        else |_|
                            .{ .text = try allocator.dupe(u8, v) },
                        .numeric => .{ .numeric = try allocator.dupe(u8, v) },
                        .json, .jsonb => .{ .json = try allocator.dupe(u8, v) },
                        .interval => blk2: {
                            break :blk2 if (Interval.fromIso8601(v)) |iv|
                                .{ .interval = iv }
                            else
                                .{ .text = try allocator.dupe(u8, v) };
                        },
                        else => .{ .text = try allocator.dupe(u8, v) },
                    };
                }
                // Without hint, try to detect
                if (v.len == 36 and isUuidFormat(v)) {
                    break :blk .{ .uuid = try allocator.dupe(u8, v) };
                }
                // Try detecting ISO 8601 duration (starts with 'P')
                if (v.len > 1 and v[0] == 'P') {
                    if (Interval.fromIso8601(v)) |iv| {
                        break :blk .{ .interval = iv };
                    }
                }
                break :blk .{ .text = try allocator.dupe(u8, v) };
            },
            .object => |obj| blk: {
                // Check if it's our "unknown" format
                if (obj.get("oid")) |oid_val| {
                    if (obj.get("hex")) |hex_val| {
                        const oid_int: i32 = @intCast(oid_val.integer);
                        const hex = hex_val.string;
                        const data = try decodeHex(allocator, hex);
                        break :blk .{ .unknown = .{ .oid = oid_int, .data = data } };
                    }
                }
                var writer = std.Io.Writer.Allocating.init(allocator);
                try std.json.Stringify.value(json_value, .{}, &writer.writer);
                break :blk .{ .json = try writer.toOwnedSlice() };
            },
            .array => blk: {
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
            .text, .bytea, .json, .numeric, .uuid => |v| allocator.free(v),
            .unknown => |v| allocator.free(v.data),
            else => {},
        }
    }
};

/// Column metadata
pub const Column = struct {
    name: []const u8,
    oid: Oid,

    /// Writes the column as JSON.
    pub fn writeJson(self: Column, writer: *std.Io.Writer) std.Io.Writer.Error!void {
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
        var out: std.Io.Writer.Allocating = .init(allocator);
        errdefer out.deinit();

        try self.writeJson(&out.writer);
        return out.toOwnedSlice();
    }

    /// Writes the result as JSON.
    pub fn writeJson(self: QueryResult, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.writeAll("{");

        // Columns
        try writer.writeAll("\"columns\":[");
        for (self.columns, 0..) |col, i| {
            if (i > 0) try writer.writeByte(',');
            try col.writeJson(writer);
        }
        try writer.writeAll("],");

        // Rows
        try writer.writeAll("\"rows\":[");
        for (self.rows, 0..) |row, i| {
            if (i > 0) try writer.writeByte(',');
            try writer.writeByte('[');
            for (row, 0..) |val, j| {
                if (j > 0) try writer.writeByte(',');
                try val.writeJson(writer);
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
            try std.json.Stringify.value(msg, .{}, writer);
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
    const pg_epoch_offset: i64 = 946684800 * 1_000_000;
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

// ============ Tests ============

test "interval ISO 8601 round-trip" {
    const iv = Interval{ .months = 14, .days = 3, .microseconds = 7_200_000_000 + 1_800_000_000 }; // 1y2m 3d 2h30m
    var buf: [128]u8 = undefined;
    const iso = iv.toIso8601(&buf);

    const parsed = Interval.fromIso8601(iso) orelse return error.ParseFailed;
    try std.testing.expectEqual(iv.months, parsed.months);
    try std.testing.expectEqual(iv.days, parsed.days);
    try std.testing.expectEqual(iv.microseconds, parsed.microseconds);
}

test "interval parse ISO 8601 basic cases" {
    // Zero
    const zero = Interval.fromIso8601("PT0S").?;
    try std.testing.expectEqual(@as(i64, 0), zero.microseconds);
    try std.testing.expectEqual(@as(i32, 0), zero.days);
    try std.testing.expectEqual(@as(i32, 0), zero.months);

    // Just days
    const days = Interval.fromIso8601("P5D").?;
    try std.testing.expectEqual(@as(i32, 5), days.days);

    // Complex
    const complex = Interval.fromIso8601("P1Y2M3DT4H5M6S").?;
    try std.testing.expectEqual(@as(i32, 14), complex.months); // 1*12 + 2
    try std.testing.expectEqual(@as(i32, 3), complex.days);
    const expected_us: i64 = 4 * 3_600_000_000 + 5 * 60_000_000 + 6 * 1_000_000;
    try std.testing.expectEqual(expected_us, complex.microseconds);
}

test "interval parse PostgreSQL text format" {
    const iv = Interval.fromIso8601("1 year 2 mons 3 days 04:05:06").?;
    try std.testing.expectEqual(@as(i32, 14), iv.months);
    try std.testing.expectEqual(@as(i32, 3), iv.days);
    const expected_us: i64 = 4 * 3_600_000_000 + 5 * 60_000_000 + 6 * 1_000_000;
    try std.testing.expectEqual(expected_us, iv.microseconds);
}

test "interval parse time-only" {
    const iv = Interval.fromIso8601("00:30:00").?;
    try std.testing.expectEqual(@as(i64, 30 * 60_000_000), iv.microseconds);
    try std.testing.expectEqual(@as(i32, 0), iv.days);
    try std.testing.expectEqual(@as(i32, 0), iv.months);
}

test "round-trip serialization" {
    const allocator = std.testing.allocator;

    var col_buf = [_]Column{
        .{ .name = "id", .oid = .int4 },
        .{ .name = "name", .oid = .text },
        .{ .name = "active", .oid = .bool_ },
        .{ .name = "duration", .oid = .interval },
    };

    var row0 = [_]Value{
        .{ .int4 = 1 },
        .{ .text = "Alice" },
        .{ .bool_ = true },
        .{ .interval = .{ .months = 0, .days = 0, .microseconds = 1_800_000_000 } }, // 30 min
    };
    var row1 = [_]Value{
        .{ .int4 = 2 },
        .{ .text = "Bob" },
        .{ .bool_ = false },
        .{ .interval = .{ .months = 14, .days = 3, .microseconds = 0 } }, // 1y2m 3d
    };

    var row_ptrs = [_][]Value{ &row0, &row1 };

    const original = QueryResult{
        .columns = &col_buf,
        .rows = &row_ptrs,
        .affected_rows = 2,
    };

    const json = try original.toJson(allocator);
    defer allocator.free(json);

    var restored = try QueryResult.fromJson(allocator, json);
    defer restored.deinit(allocator);

    try std.testing.expectEqual(original.columns.len, restored.columns.len);
    try std.testing.expectEqual(original.rows.len, restored.rows.len);

    // Check interval round-tripped
    const orig_iv = original.rows[0][3].interval;
    const rest_iv = restored.rows[0][3].interval;
    try std.testing.expectEqual(orig_iv.microseconds, rest_iv.microseconds);
    try std.testing.expectEqual(orig_iv.days, rest_iv.days);
    try std.testing.expectEqual(orig_iv.months, rest_iv.months);
}
