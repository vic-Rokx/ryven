//! The SQL behind the Database page: the row editor's (read one row as
//! text, change some of its columns, or delete it, each found by its whole
//! primary key) and the structure tab's (a table's columns, indexes and
//! constraints, and the ALTERs that change them); and the extensions
//! page's (make, update and drop an extension). Names are quoted as identifiers and values as string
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

/// `DELETE FROM … WHERE (…) OR (…);`: every row `keys` finds, each by its
/// whole primary key.
pub fn deleteMany(gpa: Allocator, schema: []const u8, name: []const u8, keys: []const []const Pair) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    try writeDeleteMany(&out.writer, schema, name, keys);
    try out.writer.writeByte(';');
    return out.toOwnedSlice();
}

fn writeDeleteMany(w: *std.Io.Writer, schema: []const u8, name: []const u8, keys: []const []const Pair) !void {
    if (keys.len == 0) return error.NoKey;
    try w.writeAll("DELETE FROM ");
    try table(w, schema, name);
    try w.writeAll(" WHERE ");
    for (keys, 0..) |key, i| {
        if (i > 0) try w.writeAll(" OR ");
        try w.writeByte('(');
        try where(w, key);
        try w.writeByte(')');
    }
}

/// `deleteMany`, as it runs: answers one row, `changed`, how many went.
pub fn deleteManyCounted(gpa: Allocator, schema: []const u8, name: []const u8, keys: []const []const Pair) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const w = &out.writer;
    try w.writeAll("WITH changed AS (");
    try writeDeleteMany(w, schema, name, keys);
    try w.writeAll(" RETURNING 1) SELECT count(*) AS changed FROM changed");
    return out.toOwnedSlice();
}

/// `INSERT INTO … (…) VALUES (…);`: the columns given, the rest left to
/// their defaults; `DEFAULT VALUES` when none is given.
pub fn insert(gpa: Allocator, schema: []const u8, name: []const u8, values: []const Pair) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    try writeInsert(&out.writer, schema, name, values);
    try out.writer.writeByte(';');
    return out.toOwnedSlice();
}

fn writeInsert(w: *std.Io.Writer, schema: []const u8, name: []const u8, values: []const Pair) !void {
    try w.writeAll("INSERT INTO ");
    try table(w, schema, name);
    if (values.len == 0) return w.writeAll(" DEFAULT VALUES");
    try w.writeAll(" (");
    for (values, 0..) |v, i| {
        if (i > 0) try w.writeAll(", ");
        try ident(w, v.column);
    }
    try w.writeAll(") VALUES (");
    for (values, 0..) |v, i| {
        if (i > 0) try w.writeAll(", ");
        try literal(w, v.value);
    }
    try w.writeByte(')');
}

/// `insert`, as it runs: answers one row, `changed`.
pub fn insertCounted(gpa: Allocator, schema: []const u8, name: []const u8, values: []const Pair) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const w = &out.writer;
    try w.writeAll("WITH changed AS (");
    try writeInsert(w, schema, name, values);
    try w.writeAll(" RETURNING 1) SELECT count(*) AS changed FROM changed");
    return out.toOwnedSlice();
}

// ── Structure ───────────────────────────────────────────────────────────
//
// A type and a default are SQL as the user wrote them (`varchar(20)`,
// `now()`), put in as they are: the structure tab is an editor for the
// statement, which it shows before it runs.

/// The table's columns, indexes, constraints and the foreign keys that
/// point at it, as rows of one answer told apart by `kind`: `column`,
/// `index`, a constraint's (`primary_key`, `foreign_key`, `unique`,
/// `check`, `exclusion`), or `referenced_by`.
pub fn structure(gpa: Allocator, name: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const w = &out.writer;
    try w.writeAll(
        \\WITH t AS (
        \\  SELECT c.oid FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
        \\  WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p') AND c.relname =
    );
    try w.writeByte(' ');
    try literal(w, name);
    try w.writeAll(
        \\
        \\)
        \\SELECT 'column' AS kind, a.attname::text AS name, a.attnum::int AS position,
        \\  format_type(a.atttypid, a.atttypmod) AS data_type,
        \\  NOT a.attnotnull AS nullable,
        \\  pg_get_expr(d.adbin, d.adrelid) AS default_value,
        \\  EXISTS (SELECT 1 FROM pg_index i WHERE i.indrelid = a.attrelid AND i.indisprimary AND a.attnum = ANY (i.indkey)) AS is_primary,
        \\  EXISTS (SELECT 1 FROM pg_index i WHERE i.indrelid = a.attrelid AND i.indisunique AND NOT i.indisprimary AND i.indnatts = 1 AND i.indkey[0] = a.attnum) AS is_unique,
        \\  (SELECT string_agg(format('%s (%I)', con.confrelid::regclass, fa.attname), ', ')
        \\   FROM pg_constraint con
        \\   JOIN pg_attribute fa ON fa.attrelid = con.confrelid AND fa.attnum = con.confkey[array_position(con.conkey, a.attnum)]
        \\   WHERE con.conrelid = a.attrelid AND con.contype = 'f' AND a.attnum = ANY (con.conkey)) AS refers_to,
        \\  NULL::text AS definition, NULL::bigint AS size_bytes, NULL::bigint AS scans,
        \\  false AS backs_constraint, NULL::text AS other_table
        \\FROM pg_attribute a JOIN t ON a.attrelid = t.oid
        \\LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
        \\WHERE a.attnum > 0 AND NOT a.attisdropped
        \\UNION ALL
        \\SELECT 'index', ci.relname::text, NULL, NULL, NULL, NULL, i.indisprimary, i.indisunique, NULL,
        \\  pg_get_indexdef(i.indexrelid), pg_relation_size(i.indexrelid), s.idx_scan,
        \\  EXISTS (SELECT 1 FROM pg_constraint con WHERE con.conindid = i.indexrelid), NULL
        \\FROM pg_index i JOIN t ON i.indrelid = t.oid
        \\JOIN pg_class ci ON ci.oid = i.indexrelid
        \\LEFT JOIN pg_stat_user_indexes s ON s.indexrelid = i.indexrelid
        \\UNION ALL
        \\SELECT CASE con.contype WHEN 'p' THEN 'primary_key' WHEN 'f' THEN 'foreign_key' WHEN 'u' THEN 'unique'
        \\    WHEN 'c' THEN 'check' WHEN 'x' THEN 'exclusion' ELSE con.contype::text END,
        \\  con.conname::text, NULL, NULL, NULL, NULL, NULL, NULL, NULL,
        \\  pg_get_constraintdef(con.oid), NULL, NULL, false, NULL
        \\FROM pg_constraint con JOIN t ON con.conrelid = t.oid
        \\WHERE con.contype IN ('p', 'f', 'u', 'c', 'x')
        \\UNION ALL
        \\SELECT 'referenced_by', con.conname::text, NULL, NULL, NULL, NULL, NULL, NULL, NULL,
        \\  pg_get_constraintdef(con.oid), NULL, NULL, false, con.conrelid::regclass::text
        \\FROM pg_constraint con JOIN t ON con.confrelid = t.oid
        \\WHERE con.contype = 'f'
        \\ORDER BY kind, position NULLS LAST, name
    );
    return out.toOwnedSlice();
}

/// A column as the structure tab's form holds it.
pub const ColumnSpec = struct {
    name: []const u8,
    /// SQL, as written: `text`, `varchar(20)`, `numeric(10,2)`.
    data_type: []const u8,
    nullable: bool,
    /// An SQL expression, as written; empty for none.
    default: []const u8,
};

fn alterTable(w: *std.Io.Writer, name: []const u8) !void {
    try w.writeAll("ALTER TABLE ");
    try table(w, "public", name);
    try w.writeByte(' ');
}

/// `ALTER TABLE … ADD COLUMN …;`
pub fn addColumn(gpa: Allocator, name: []const u8, column: ColumnSpec) ![]u8 {
    if (column.name.len == 0) return error.NoName;
    if (column.data_type.len == 0) return error.NoType;
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const w = &out.writer;
    try alterTable(w, name);
    try w.writeAll("ADD COLUMN ");
    try ident(w, column.name);
    try w.print(" {s}", .{column.data_type});
    if (column.default.len > 0) try w.print(" DEFAULT {s}", .{column.default});
    if (!column.nullable) try w.writeAll(" NOT NULL");
    try w.writeByte(';');
    return out.toOwnedSlice();
}

/// The statements that make column `before` into `after`, one per line,
/// in an order that holds: the type and default and nullability under the
/// old name, then the rename. Empty when nothing changed.
pub fn alterColumn(gpa: Allocator, name: []const u8, before: ColumnSpec, after: ColumnSpec) ![]u8 {
    if (after.name.len == 0) return error.NoName;
    if (after.data_type.len == 0) return error.NoType;
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const w = &out.writer;
    if (!std.mem.eql(u8, before.data_type, after.data_type)) {
        try alterTable(w, name);
        try w.writeAll("ALTER COLUMN ");
        try ident(w, before.name);
        try w.print(" TYPE {s} USING ", .{after.data_type});
        try ident(w, before.name);
        try w.print("::{s};\n", .{after.data_type});
    }
    if (!std.mem.eql(u8, before.default, after.default)) {
        try alterTable(w, name);
        try w.writeAll("ALTER COLUMN ");
        try ident(w, before.name);
        if (after.default.len > 0) try w.print(" SET DEFAULT {s};\n", .{after.default}) else try w.writeAll(" DROP DEFAULT;\n");
    }
    if (before.nullable != after.nullable) {
        try alterTable(w, name);
        try w.writeAll("ALTER COLUMN ");
        try ident(w, before.name);
        try w.writeAll(if (after.nullable) " DROP NOT NULL;\n" else " SET NOT NULL;\n");
    }
    if (!std.mem.eql(u8, before.name, after.name)) {
        try alterTable(w, name);
        try w.writeAll("RENAME COLUMN ");
        try ident(w, before.name);
        try w.writeAll(" TO ");
        try ident(w, after.name);
        try w.writeAll(";\n");
    }
    // Without the last line's newline.
    if (out.written().len > 0) out.shrinkRetainingCapacity(out.written().len - 1);
    return out.toOwnedSlice();
}

/// `ALTER TABLE … DROP COLUMN …;`
pub fn dropColumn(gpa: Allocator, name: []const u8, column: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    try alterTable(&out.writer, name);
    try out.writer.writeAll("DROP COLUMN ");
    try ident(&out.writer, column);
    try out.writer.writeByte(';');
    return out.toOwnedSlice();
}

/// `CREATE [UNIQUE] INDEX ON … (…);`, Postgres naming it.
pub fn createIndex(gpa: Allocator, name: []const u8, columns: []const []const u8, unique: bool) ![]u8 {
    if (columns.len == 0) return error.NoColumns;
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const w = &out.writer;
    try w.writeAll(if (unique) "CREATE UNIQUE INDEX ON " else "CREATE INDEX ON ");
    try table(w, "public", name);
    try w.writeAll(" (");
    for (columns, 0..) |c, i| {
        if (i > 0) try w.writeAll(", ");
        try ident(w, c);
    }
    try w.writeAll(");");
    return out.toOwnedSlice();
}

/// `DROP INDEX …;`
pub fn dropIndex(gpa: Allocator, index: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    try out.writer.writeAll("DROP INDEX ");
    try table(&out.writer, "public", index);
    try out.writer.writeByte(';');
    return out.toOwnedSlice();
}

/// What can be done to an extension.
pub const ExtensionChange = enum { create, update, drop };

/// `CREATE EXTENSION IF NOT EXISTS "x" CASCADE;` (with what it requires),
/// `ALTER EXTENSION "x" UPDATE;` (to the newest available), or
/// `DROP EXTENSION "x";`, without CASCADE: Postgres refuses while anything
/// still uses it, and says what.
pub fn extension(gpa: Allocator, change: ExtensionChange, name: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    try out.writer.writeAll(switch (change) {
        .create => "CREATE EXTENSION IF NOT EXISTS ",
        .update => "ALTER EXTENSION ",
        .drop => "DROP EXTENSION ",
    });
    try ident(&out.writer, name);
    try out.writer.writeAll(switch (change) {
        .create => " CASCADE;",
        .update => " UPDATE;",
        .drop => ";",
    });
    return out.toOwnedSlice();
}

/// `ALTER TABLE … DROP CONSTRAINT …;`
pub fn dropConstraint(gpa: Allocator, name: []const u8, constraint: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    try alterTable(&out.writer, name);
    try out.writer.writeAll("DROP CONSTRAINT ");
    try ident(&out.writer, constraint);
    try out.writer.writeByte(';');
    return out.toOwnedSlice();
}

/// A column of a table to be made; `primary` columns make its key.
pub const NewColumn = struct {
    spec: ColumnSpec,
    primary: bool = false,
};

/// `CREATE TABLE "public"."name" (…);`, a column to a line and the
/// primary key, if any, last.
pub fn createTable(gpa: Allocator, name: []const u8, columns: []const NewColumn) ![]u8 {
    if (name.len == 0) return error.NoTableName;
    if (columns.len == 0) return error.NoColumns;
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const w = &out.writer;
    try w.writeAll("CREATE TABLE ");
    try table(w, "public", name);
    try w.writeAll(" (");
    var keys: usize = 0;
    for (columns, 0..) |c, i| {
        if (c.spec.name.len == 0) return error.NoName;
        if (c.spec.data_type.len == 0) return error.NoType;
        if (i > 0) try w.writeByte(',');
        try w.writeAll("\n  ");
        try ident(w, c.spec.name);
        try w.print(" {s}", .{c.spec.data_type});
        if (c.spec.default.len > 0) try w.print(" DEFAULT {s}", .{c.spec.default});
        if (!c.spec.nullable and !c.primary) try w.writeAll(" NOT NULL");
        if (c.primary) keys += 1;
    }
    if (keys > 0) {
        try w.writeAll(",\n  PRIMARY KEY (");
        var n: usize = 0;
        for (columns) |c| {
            if (!c.primary) continue;
            if (n > 0) try w.writeAll(", ");
            try ident(w, c.spec.name);
            n += 1;
        }
        try w.writeByte(')');
    }
    try w.writeAll("\n);");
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

test "a column is added with its type, default and NOT NULL" {
    const sql = try addColumn(testing.allocator, "orders", .{ .name = "status", .data_type = "varchar(20)", .nullable = false, .default = "'new'" });
    defer testing.allocator.free(sql);
    try testing.expectEqualStrings(
        \\ALTER TABLE "public"."orders" ADD COLUMN "status" varchar(20) DEFAULT 'new' NOT NULL;
    , sql);
}

test "a column changes in an order that holds, the rename last" {
    const before: ColumnSpec = .{ .name = "qty", .data_type = "integer", .nullable = true, .default = "" };
    const sql = try alterColumn(testing.allocator, "orders", before, .{ .name = "quantity", .data_type = "bigint", .nullable = false, .default = "1" });
    defer testing.allocator.free(sql);
    try testing.expectEqualStrings(
        \\ALTER TABLE "public"."orders" ALTER COLUMN "qty" TYPE bigint USING "qty"::bigint;
        \\ALTER TABLE "public"."orders" ALTER COLUMN "qty" SET DEFAULT 1;
        \\ALTER TABLE "public"."orders" ALTER COLUMN "qty" SET NOT NULL;
        \\ALTER TABLE "public"."orders" RENAME COLUMN "qty" TO "quantity";
    , sql);
}

test "an unchanged column needs no statement, and a dropped default drops" {
    const c: ColumnSpec = .{ .name = "a", .data_type = "text", .nullable = true, .default = "'x'" };
    const none = try alterColumn(testing.allocator, "t", c, c);
    defer testing.allocator.free(none);
    try testing.expectEqualStrings("", none);
    var after = c;
    after.default = "";
    const drop = try alterColumn(testing.allocator, "t", c, after);
    defer testing.allocator.free(drop);
    try testing.expectEqualStrings(
        \\ALTER TABLE "public"."t" ALTER COLUMN "a" DROP DEFAULT;
    , drop);
}

test "indexes, constraints and columns are dropped and made by quoted name" {
    const a = try createIndex(testing.allocator, "t", &.{ "a", "b\"c" }, true);
    defer testing.allocator.free(a);
    try testing.expectEqualStrings(
        \\CREATE UNIQUE INDEX ON "public"."t" ("a", "b""c");
    , a);
    const b = try dropIndex(testing.allocator, "t_a_idx");
    defer testing.allocator.free(b);
    try testing.expectEqualStrings(
        \\DROP INDEX "public"."t_a_idx";
    , b);
    const c = try dropConstraint(testing.allocator, "t", "t_b_check");
    defer testing.allocator.free(c);
    try testing.expectEqualStrings(
        \\ALTER TABLE "public"."t" DROP CONSTRAINT "t_b_check";
    , c);
    const d = try dropColumn(testing.allocator, "t", "old");
    defer testing.allocator.free(d);
    try testing.expectEqualStrings(
        \\ALTER TABLE "public"."t" DROP COLUMN "old";
    , d);
}

test "the structure query names the table as a literal" {
    const sql = try structure(testing.allocator, "it's");
    defer testing.allocator.free(sql);
    try testing.expect(std.mem.indexOf(u8, sql, "c.relname = 'it''s'\n") != null);
}

test "a table is made a column to a line, its primary key last" {
    const sql = try createTable(testing.allocator, "gift \"cards\"", &.{
        .{ .spec = .{ .name = "id", .data_type = "bigint GENERATED ALWAYS AS IDENTITY", .nullable = false, .default = "" }, .primary = true },
        .{ .spec = .{ .name = "code", .data_type = "text", .nullable = false, .default = "" } },
        .{ .spec = .{ .name = "created_at", .data_type = "timestamptz", .nullable = false, .default = "now()" } },
        .{ .spec = .{ .name = "note", .data_type = "text", .nullable = true, .default = "" } },
    });
    defer testing.allocator.free(sql);
    try testing.expectEqualStrings(
        \\CREATE TABLE "public"."gift ""cards""" (
        \\  "id" bigint GENERATED ALWAYS AS IDENTITY,
        \\  "code" text NOT NULL,
        \\  "created_at" timestamptz DEFAULT now() NOT NULL,
        \\  "note" text,
        \\  PRIMARY KEY ("id")
        \\);
    , sql);
}

test "a table needs a name, and each column a name and a type" {
    const ok: NewColumn = .{ .spec = .{ .name = "a", .data_type = "text", .nullable = true, .default = "" } };
    try testing.expectError(error.NoTableName, createTable(testing.allocator, "", &.{ok}));
    try testing.expectError(error.NoColumns, createTable(testing.allocator, "t", &.{}));
    try testing.expectError(error.NoType, createTable(testing.allocator, "t", &.{.{ .spec = .{ .name = "a", .data_type = "", .nullable = true, .default = "" } }}));
}

test "a row is inserted with the columns given, or with every default" {
    const sql = try insert(testing.allocator, "public", "t", &.{
        .{ .column = "code", .value = "it's" },
        .{ .column = "note", .value = null },
    });
    defer testing.allocator.free(sql);
    try testing.expectEqualStrings(
        \\INSERT INTO "public"."t" ("code", "note") VALUES ('it''s', NULL);
    , sql);
    const none = try insertCounted(testing.allocator, "public", "t", &.{});
    defer testing.allocator.free(none);
    try testing.expectEqualStrings(
        \\WITH changed AS (INSERT INTO "public"."t" DEFAULT VALUES RETURNING 1) SELECT count(*) AS changed FROM changed
    , none);
}

test "several rows are deleted at once, each by its whole key" {
    const sql = try deleteMany(testing.allocator, "public", "stock", &.{
        &.{ .{ .column = "shop", .value = "7" }, .{ .column = "sku", .value = "A-1" } },
        &.{ .{ .column = "shop", .value = "8" }, .{ .column = "sku", .value = "B-2" } },
    });
    defer testing.allocator.free(sql);
    try testing.expectEqualStrings(
        \\DELETE FROM "public"."stock" WHERE ("shop" = '7' AND "sku" = 'A-1') OR ("shop" = '8' AND "sku" = 'B-2');
    , sql);
    try testing.expectError(error.NoKey, deleteMany(testing.allocator, "public", "t", &.{}));
}

test "an extension is made with what it needs, updated, or dropped only when nothing uses it" {
    const cases = [_]struct { ExtensionChange, []const u8, []const u8 }{
        .{ .create, "earthdistance", \\CREATE EXTENSION IF NOT EXISTS "earthdistance" CASCADE;
        },
        .{ .update, "pg_stat_statements", \\ALTER EXTENSION "pg_stat_statements" UPDATE;
        },
        .{ .drop, "uuid-ossp", \\DROP EXTENSION "uuid-ossp";
        },
        .{ .drop, "odd\"name", \\DROP EXTENSION "odd""name";
        },
    };
    for (cases) |c| {
        const sql = try extension(testing.allocator, c[0], c[1]);
        defer testing.allocator.free(sql);
        try testing.expectEqualStrings(c[2], sql);
    }
}
