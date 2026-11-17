//! The SQL behind the Database page's row editor: read one row as text,
//! change some of its columns, or delete it, each found by its whole
//! primary key. Names are quoted as identifiers and values as string
//! literals, which Postgres reads as the column's type. That assumes
//! `standard_conforming_strings`, on by default since Postgres 9.1 (a
//! backslash is then an ordinary character).
//!
//! Pure: no vapor, so `zig test src/routes/acorn/sql_edit.zig` runs it.
const std = @import("std");
const Allocator = std.mem.Allocator;

/// A column and its value as text; `null` is SQL's NULL.
pub const Pair = struct {
    column: []const u8,
    value: ?[]const u8,
};

/// `"name"`, with any `"` doubled.
pub fn ident(w: *std.Io.Writer, name: []const u8) !void {
    try w.writeByte('"');
    for (name) |c| {
        if (c == '"') try w.writeByte('"');
        try w.writeByte(c);
    }
    try w.writeByte('"');
}

/// `'text'`, with any `'` doubled; `NULL` for null.
pub fn literal(w: *std.Io.Writer, value: ?[]const u8) !void {
    const v = value orelse return w.writeAll("NULL");
    try w.writeByte('\'');
    for (v) |c| {
        if (c == '\'') try w.writeByte('\'');
        try w.writeByte(c);
    }
    try w.writeByte('\'');
}

fn table(w: *std.Io.Writer, schema: []const u8, name: []const u8) !void {
    try ident(w, schema);
    try w.writeByte('.');
    try ident(w, name);
}

/// `"id" = '5' AND "region" = 'eu'`. A key is never NULL.
fn where(w: *std.Io.Writer, key: []const Pair) !void {
    if (key.len == 0) return error.NoKey;
    for (key, 0..) |k, i| {
        if (i > 0) try w.writeAll(" AND ");
        try ident(w, k.column);
        try w.writeAll(" = ");
        try literal(w, k.value orelse return error.NullKey);
    }
}

/// The row `key` finds, every one of `columns` as text (as Postgres
/// writes it, so it reads back as the same value), named as the column.
pub fn selectRow(gpa: Allocator, schema: []const u8, name: []const u8, columns: []const []const u8, key: []const Pair) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const w = &out.writer;
    try w.writeAll("SELECT ");
    for (columns, 0..) |c, i| {
        if (i > 0) try w.writeAll(", ");
        try ident(w, c);
        try w.writeAll("::text AS ");
        try ident(w, c);
    }
    try w.writeAll(" FROM ");
    try table(w, schema, name);
    try w.writeAll(" WHERE ");
    try where(w, key);
    return out.toOwnedSlice();
}

/// `UPDATE … SET … WHERE …;`, as the editor shows it before it runs.
pub fn update(gpa: Allocator, schema: []const u8, name: []const u8, set: []const Pair, key: []const Pair) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    try writeUpdate(&out.writer, schema, name, set, key);
    try out.writer.writeByte(';');
    return out.toOwnedSlice();
}

fn writeUpdate(w: *std.Io.Writer, schema: []const u8, name: []const u8, set: []const Pair, key: []const Pair) !void {
    if (set.len == 0) return error.NothingToSet;
    try w.writeAll("UPDATE ");
    try table(w, schema, name);
    try w.writeAll(" SET ");
    for (set, 0..) |s, i| {
        if (i > 0) try w.writeAll(", ");
        try ident(w, s.column);
        try w.writeAll(" = ");
        try literal(w, s.value);
    }
    try w.writeAll(" WHERE ");
    try where(w, key);
}

/// `update`, as it runs: answers one row, `changed`, how many rows it
/// changed (1, or 0 when the row has gone).
pub fn updateCounted(gpa: Allocator, schema: []const u8, name: []const u8, set: []const Pair, key: []const Pair) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const w = &out.writer;
    try w.writeAll("WITH changed AS (");
    try writeUpdate(w, schema, name, set, key);
    try w.writeAll(" RETURNING 1) SELECT count(*) AS changed FROM changed");
    return out.toOwnedSlice();
}

/// `DELETE FROM … WHERE …;`, as the editor shows it.
pub fn delete(gpa: Allocator, schema: []const u8, name: []const u8, key: []const Pair) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    try writeDelete(&out.writer, schema, name, key);
    try out.writer.writeByte(';');
    return out.toOwnedSlice();
}

fn writeDelete(w: *std.Io.Writer, schema: []const u8, name: []const u8, key: []const Pair) !void {
    try w.writeAll("DELETE FROM ");
    try table(w, schema, name);
    try w.writeAll(" WHERE ");
    try where(w, key);
}

/// `delete`, as it runs: answers one row, `changed`.
pub fn deleteCounted(gpa: Allocator, schema: []const u8, name: []const u8, key: []const Pair) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const w = &out.writer;
    try w.writeAll("WITH changed AS (");
    try writeDelete(w, schema, name, key);
    try w.writeAll(" RETURNING 1) SELECT count(*) AS changed FROM changed");
    return out.toOwnedSlice();
}

const testing = std.testing;

test "names and values are quoted, and their quotes doubled" {
    const sql = try update(testing.allocator, "public", "we\"ird", &.{
        .{ .column = "note", .value = "it's \\ fine" },
        .{ .column = "gone", .value = null },
    }, &.{.{ .column = "id", .value = "5" }});
    defer testing.allocator.free(sql);
    try testing.expectEqualStrings(
        \\UPDATE "public"."we""ird" SET "note" = 'it''s \ fine', "gone" = NULL WHERE "id" = '5';
    , sql);
}

test "a key of several columns finds the row by all of them" {
    const sql = try delete(testing.allocator, "public", "stock", &.{
        .{ .column = "shop", .value = "7" },
        .{ .column = "sku", .value = "A-1" },
    });
    defer testing.allocator.free(sql);
    try testing.expectEqualStrings(
        \\DELETE FROM "public"."stock" WHERE "shop" = '7' AND "sku" = 'A-1';
    , sql);
}

test "as they run, the changes count the rows" {
    const sql = try updateCounted(testing.allocator, "public", "t", &.{.{ .column = "a", .value = "1" }}, &.{.{ .column = "id", .value = "2" }});
    defer testing.allocator.free(sql);
    try testing.expectEqualStrings(
        \\WITH changed AS (UPDATE "public"."t" SET "a" = '1' WHERE "id" = '2' RETURNING 1) SELECT count(*) AS changed FROM changed
    , sql);
    const gone = try deleteCounted(testing.allocator, "public", "t", &.{.{ .column = "id", .value = "2" }});
    defer testing.allocator.free(gone);
    try testing.expectEqualStrings(
        \\WITH changed AS (DELETE FROM "public"."t" WHERE "id" = '2' RETURNING 1) SELECT count(*) AS changed FROM changed
    , gone);
}

test "a row is read with each column as text" {
    const sql = try selectRow(testing.allocator, "public", "t", &.{ "id", "data" }, &.{.{ .column = "id", .value = "2" }});
    defer testing.allocator.free(sql);
    try testing.expectEqualStrings(
        \\SELECT "id"::text AS "id", "data"::text AS "data" FROM "public"."t" WHERE "id" = '2'
    , sql);
}

test "no key, a NULL key, or nothing to set is refused" {
    try testing.expectError(error.NoKey, delete(testing.allocator, "public", "t", &.{}));
    try testing.expectError(error.NullKey, delete(testing.allocator, "public", "t", &.{.{ .column = "id", .value = null }}));
    try testing.expectError(error.NothingToSet, update(testing.allocator, "public", "t", &.{}, &.{.{ .column = "id", .value = "1" }}));
}
