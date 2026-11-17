//! The Database page's structure tab: a table's columns, indexes,
//! constraints and the foreign keys that point at it, read from the
//! catalogs (`sql_edit.structure`). A column is added, changed or
//! dropped, an index made or dropped, a constraint dropped, each through
//! a form that shows the SQL before it runs. It runs through /sql_raw,
//! so READ_ONLY and the sign-in hold as in the editor; a drop takes a
//! second press.
const std = @import("std");
const Vapor = @import("vapor");
const Text = Vapor.Text;
const Box = Vapor.Box;
const Row = Vapor.Row;
const Stack = Vapor.Stack;
const Icon = Vapor.Icon;
const Button = Vapor.Button;
const Toast = @import("opaque-ui").Toast;
const backend = @import("../backend.zig");
const Overview = @import("Overview.zig");
const QueryStore = @import("QueryStore.zig");
const sql_edit = @import("sql_edit.zig");
const Theme = Overview.Theme;
const Answer = Overview.Answer;
const text = Overview.text;
const int = Overview.int;
const mono = "IBM Plex Mono,monospace";

/// Called once a change has run, so the page reads the table again.
pub var on_changed: ?*const fn () void = null;
/// Called with a new table's name once it is made, so the page shows it.
pub var on_created: ?*const fn ([]const u8) void = null;

var answer: Overview.Section = .{ .path = "/sql_raw" };
/// The table `answer` is about.
var table_name: []const u8 = "";
var name_buf: [256]u8 = undefined;

/// What the form below the lists is doing.
const Form = union(enum) {
    none,
    add_column,
    /// The column's name, as it was read.
    column: []const u8,
    add_index,
    create_table,
};

/// A column of the table being made, as its row of the form holds it.
const NewDraft = struct {
    name: []const u8 = "",
    data_type: []const u8 = "",
    default: []const u8 = "",
    primary: bool = false,
    not_null: bool = false,
};
/// Fixed, so the fields bound to them keep their addresses.
var new_columns: [24]NewDraft = @splat(.{});
var new_count: usize = 0;
var new_table_name: []const u8 = "";
var form: Form = .none;
/// Holds the form's drafts; reset when a form opens.
var form_arena: std.heap.ArenaAllocator = undefined;
var before: sql_edit.ColumnSpec = .{ .name = "", .data_type = "", .nullable = true, .default = "" };
var draft_name: []const u8 = "";
var draft_type: []const u8 = "";
var draft_default: []const u8 = "";
var draft_nullable = true;
var index_columns: std.ArrayList([]const u8) = .empty;
var index_unique = false;
/// What a first press of a drop was for, to be pressed again.
var confirming: []const u8 = "";
var running = false;
/// A column to open the form for once the table is read (Edit Column
/// from the table's header).
var pending_column: ?[]const u8 = null;

pub fn init() void {
    answer.arena = .init(Vapor.lib.allocator_global);
    form_arena = .init(Vapor.lib.allocator_global);
}

/// Reads `name`'s structure; the form closes.
pub fn load(name: []const u8) void {
    if (name.len == 0) return;
    const n = @min(name.len, name_buf.len);
    // `name` may be `table_name` itself (a reload).
    std.mem.copyForwards(u8, name_buf[0..n], name[0..n]);
    table_name = name_buf[0..n];
    form = .none;
    confirming = "";
    answer.state = .loading;
    const sql = sql_edit.structure(Vapor.arena(.frame), table_name) catch return;
    Vapor.fetch(backend.url("/sql_raw"), .{
        .method = .POST,
        .use_credentials = true,
        .body = sql,
    }).handle(took, .{});
}

fn took(result: Vapor.Fetch.Result) void {
    Overview.Section.take(result, &answer);
    if (pending_column) |name| {
        pending_column = null;
        editColumn(name);
    }
}

fn reload() void {
    load(table_name);
}

/// Opens the form for adding a column.
pub fn addColumn() void {
    _ = form_arena.reset(.retain_capacity);
    before = .{ .name = "", .data_type = "", .nullable = true, .default = "" };
    draft_name = "";
    draft_type = "text";
    draft_default = "";
    draft_nullable = true;
    confirming = "";
    form = .add_column;
}

/// Opens the form for column `name`, once the table is read.
pub fn editColumn(name: []const u8) void {
    const a = switch (answer.state) {
        .ready => |a| a,
        else => {
            pending_column = Vapor.persist.dupe(name);
            return;
        },
    };
    for (a.rows) |row| {
        if (!isKind(a, row, "column") or !std.mem.eql(u8, text(a.get(row, "name")), name)) continue;
        _ = form_arena.reset(.retain_capacity);
        const arena = form_arena.allocator();
        before = .{
            .name = arena.dupe(u8, name) catch return,
            .data_type = arena.dupe(u8, text(a.get(row, "data_type"))) catch return,
            .nullable = a.get(row, "nullable") == .bool and a.get(row, "nullable").bool,
            .default = arena.dupe(u8, text(a.get(row, "default_value"))) catch return,
        };
        draft_name = before.name;
        draft_type = before.data_type;
        draft_default = before.default;
        draft_nullable = before.nullable;
        confirming = "";
        form = .{ .column = before.name };
        return;
    }
}

/// Opens the form for a new table: an `id` key and a `created_at` to start.
pub fn createTable() void {
    _ = form_arena.reset(.retain_capacity);
    new_table_name = "";
    new_columns = @splat(.{});
    new_columns[0] = .{ .name = "id", .data_type = "bigint GENERATED ALWAYS AS IDENTITY", .primary = true };
    new_columns[1] = .{ .name = "created_at", .data_type = "timestamptz", .default = "now()", .not_null = true };
    new_count = 2;
    confirming = "";
    form = .create_table;
}

fn addNewColumn() void {
    if (new_count >= new_columns.len) return;
    new_columns[new_count] = .{ .data_type = "text" };
    new_count += 1;
}

fn removeNewColumn(i: usize) void {
    if (i >= new_count) return;
    var n = i;
    while (n + 1 < new_count) : (n += 1) new_columns[n] = new_columns[n + 1];
    new_count -= 1;
    new_columns[new_count] = .{};
}

fn togglePrimary(i: usize) void {
    new_columns[i].primary = !new_columns[i].primary;
}

fn toggleNotNull(i: usize) void {
    new_columns[i].not_null = !new_columns[i].not_null;
}

fn trim(v: []const u8) []const u8 {
    return std.mem.trim(u8, v, " \t\r\n");
}

fn openIndexForm() void {
    _ = form_arena.reset(.retain_capacity);
    index_columns = .empty;
    index_unique = false;
    confirming = "";
    form = .add_index;
}

fn closeForm() void {
    form = .none;
    confirming = "";
}

fn after() sql_edit.ColumnSpec {
    return .{
        .name = std.mem.trim(u8, draft_name, " \t\r\n"),
        .data_type = std.mem.trim(u8, draft_type, " \t\r\n"),
        .nullable = draft_nullable,
        .default = std.mem.trim(u8, draft_default, " \t\r\n"),
    };
}

/// The form's SQL; empty when there is nothing to run, or an error to say.
fn formSql() ![]const u8 {
    const arena = Vapor.arena(.frame);
    return switch (form) {
        .none => "",
        .add_column => sql_edit.addColumn(arena, table_name, after()),
        .column => sql_edit.alterColumn(arena, table_name, before, after()),
        .add_index => sql_edit.createIndex(arena, table_name, index_columns.items, index_unique),
        .create_table => blk: {
            const columns = try arena.alloc(sql_edit.NewColumn, new_count);
            for (new_columns[0..new_count], columns) |d, *c| c.* = .{
                .spec = .{ .name = trim(d.name), .data_type = trim(d.data_type), .nullable = !d.not_null, .default = trim(d.default) },
                .primary = d.primary,
            };
            break :blk sql_edit.createTable(arena, trim(new_table_name), columns);
        },
    };
}

fn setNullable(nullable: bool) void {
    draft_nullable = nullable;
}

fn setType(data_type: []const u8) void {
    draft_type = data_type;
}

fn toggleIndexColumn(name: []const u8) void {
    for (index_columns.items, 0..) |c, i| {
        if (std.mem.eql(u8, c, name)) {
            _ = index_columns.orderedRemove(i);
            return;
        }
    }
    index_columns.append(form_arena.allocator(), form_arena.allocator().dupe(u8, name) catch return) catch {};
}

fn toggleUnique() void {
    index_unique = !index_unique;
}

fn runForm() void {
    const sql = formSql() catch return;
    if (sql.len > 0) run(sql);
}

fn openInEditor() void {
    const sql = formSql() catch return;
    if (sql.len == 0) return;
    QueryStore.addQueryWith(sql);
    Vapor.navigate("/sql_editor");
}

const Drop = enum { column, index, constraint };

/// The first press asks; the second runs.
fn drop(what: Drop, name: []const u8) void {
    const key = Vapor.fmtln("{s} {s}", .{ @tagName(what), name });
    if (!std.mem.eql(u8, confirming, key)) {
        confirming = Vapor.persist.dupe(key);
        return;
    }
    confirming = "";
    const arena = Vapor.arena(.frame);
    const sql = switch (what) {
        .column => sql_edit.dropColumn(arena, table_name, name),
        .index => sql_edit.dropIndex(arena, name),
        .constraint => sql_edit.dropConstraint(arena, table_name, name),
    } catch return;
    run(sql);
}

fn run(sql: []const u8) void {
    if (running) return;
    running = true;
    Vapor.fetch(backend.url("/sql_raw"), .{
        .method = .POST,
        .use_credentials = true,
        .body = sql,
    }).handle(ran, .{});
}

fn ran(result: Vapor.Fetch.Result) void {
    running = false;
    switch (result) {
        .ok => {
            if (form == .create_table) {
                const name = trim(new_table_name);
                Toast.success(.{ .title = "Made", .description = Vapor.fmtln("{s} was made", .{name}) });
                form = .none;
                if (on_created) |f| f(name);
                return;
            }
            Toast.success(.{ .title = "Done", .description = Vapor.fmtln("{s} was changed", .{table_name}) });
            form = .none;
            reload();
            if (on_changed) |f| f();
        },
        .err => |resp| {
            const Pg = struct { code: []const u8 = "", message: []const u8 = "" };
            const pg = std.json.parseFromSliceLeaky(Pg, Vapor.arena(.frame), resp.body, .{ .ignore_unknown_fields = true }) catch Pg{ .message = resp.body };
            if (std.mem.eql(u8, pg.code, "25006")) {
                Toast.err(.{ .title = "Read-only", .description = "The dashboard is read-only (READ_ONLY=1); nothing was changed" });
                return;
            }
            Toast.err(.{ .title = "Postgres refused", .description = if (pg.message.len > 0) pg.message else "The backend could not be reached" });
        },
    }
}

fn isKind(a: Answer, row: []const std.json.Value, kind: []const u8) bool {
    return std.mem.eql(u8, text(a.get(row, "kind")), kind);
}

fn flag(a: Answer, row: []const std.json.Value, name: []const u8) bool {
    const v = a.get(row, name);
    return v == .bool and v.bool;
}

/// "foreign key", for `foreign_key`.
fn kindLabel(kind: []const u8) []const u8 {
    const label = Vapor.arena(.frame).dupe(u8, kind) catch return kind;
    std.mem.replaceScalar(u8, label, '_', ' ');
    return label;
}

fn isConstraint(kind: []const u8) bool {
    for ([_][]const u8{ "primary_key", "foreign_key", "unique", "check", "exclusion" }) |k| {
        if (std.mem.eql(u8, kind, k)) return true;
    }
    return false;
}

// ── View ────────────────────────────────────────────────────────────────

pub fn render(name: []const u8) void {
    if (form == .create_table) return Stack()
        .width(.percent(100))
        .height(.expand)
        .scroll(.scrollY())
        .padding(.{ .top = 16, .bottom = 64 })
        .children({
        CreateTableForm();
    });
    if (name.len == 0) return Stack().spacing(12).padding(.{ .top = 16 }).children({
        Text("No tables yet.").font(15, 300, .palette(.text_color)).end();
        if (!Overview.read_only) Action(createTable, .{}, .plus, "New table", .solid);
    });
    Stack()
        .width(.percent(100))
        .height(.expand)
        .scroll(.scrollY())
        .spacing(36)
        .padding(.{ .top = 16, .bottom = 64 })
        .children({
        if (Overview.read_only) Text("The dashboard is read-only (READ_ONLY=1): the structure can be read here, not changed.")
            .font(13, 300, Theme.text_muted)
            .end();
        switch (answer.state) {
            .loading => Text("Loading…").font(14, 300, Theme.text_secondary).end(),
            .failed => |f| Overview.Problem(f.message),
            .ready => |a| if (a.rows.len == 0)
                Overview.Problem(Vapor.fmtln("There is no table public.{s}.", .{table_name}))
            else
                Sections(a),
        }
    });
}

fn Sections(a: Answer) void {
    Section("Columns", if (Overview.read_only) null else "Add column", addColumn, .{});
    if (form == .add_column) ColumnForm(a);
    Stack().width(.percent(100)).children({
        for (a.rows) |row| {
            if (!isKind(a, row, "column")) continue;
            Column(a, row);
            if (form == .column and std.mem.eql(u8, form.column, text(a.get(row, "name")))) ColumnForm(a);
        }
    });

    Section("Indexes", if (Overview.read_only) null else "Add index", openIndexForm, .{});
    if (form == .add_index) IndexForm(a);
    Stack().width(.percent(100)).children({
        var any = false;
        for (a.rows) |row| {
            if (!isKind(a, row, "index")) continue;
            any = true;
            Index(a, row);
        }
        if (!any) Empty("No indexes.");
    });

    Section("Constraints", null, closeForm, .{});
    Stack().width(.percent(100)).children({
        var any = false;
        for (a.rows) |row| {
            if (!isConstraint(text(a.get(row, "kind")))) continue;
            any = true;
            Constraint(a, row);
        }
        if (!any) Empty("No constraints.");
    });

    Section("Referenced by", null, closeForm, .{});
    Stack().width(.percent(100)).children({
        var any = false;
        for (a.rows) |row| {
            if (!isKind(a, row, "referenced_by")) continue;
            any = true;
            Line(.{
                .name = text(a.get(row, "other_table")),
                .detail = text(a.get(row, "definition")),
                .note = text(a.get(row, "name")),
            });
        }
        if (!any) Empty("No other table points at this one.");
    });
}

/// A heading, with a button for its form when there is one.
fn Section(title: []const u8, action: ?[]const u8, comptime f: anytype, args: anytype) void {
    Row()
        .width(.percent(100))
        .layout(.x_between_center)
        .border(.bottom(1, .palette(.border_color_light)))
        .padding(.{ .bottom = 8 })
        .children({
        Text(title).font(18, 300, .palette(.text_color)).end();
        if (action) |label| Action(f, args, .plus, label, .plain);
    });
}

fn Empty(message: []const u8) void {
    Text(message).font(13, 300, Theme.text_secondary).padding(.xy(0, 10)).end();
}

fn Tag(label: []const u8) void {
    Text(label)
        .fontFamily(mono)
        .font(11, 400, .palette(.text_color))
        .padding(.xy(6, 2))
        .border(.thin(.palette(.border_color_light)))
        .inlineStyle("white-space: nowrap;", .{})
        .end();
}

fn Column(a: Answer, row: []const std.json.Value) void {
    const name = text(a.get(row, "name"));
    const default = text(a.get(row, "default_value"));
    const refers_to = text(a.get(row, "refers_to"));
    Row()
        .width(.percent(100))
        .layout(.x_between_center)
        .wrap(.wrap)
        .spacing(12)
        .padding(.xy(0, 12))
        .border(.bottom(1, .palette(.border_color_light)))
        .children({
        Row()
            .layout(.left_center)
            .wrap(.wrap)
            .spacing(10)
            .inlineStyle("min-width: 0; flex: 1 1 320px;", .{})
            .children({
            Text(name).fontFamily(mono).font(14, 400, .palette(.text_color)).inlineStyle("overflow-wrap: anywhere;", .{}).end();
            Text(text(a.get(row, "data_type"))).fontFamily(mono).font(13, 300, Theme.text_muted).end();
            if (flag(a, row, "is_primary")) Tag("primary key");
            if (flag(a, row, "is_unique")) Tag("unique");
            if (!flag(a, row, "nullable")) Tag("not null");
            if (default.len > 0) Text(Vapor.fmtln("default {s}", .{default})).fontFamily(mono).font(12, 300, Theme.text_muted).inlineStyle("overflow-wrap: anywhere;", .{}).end();
            if (refers_to.len > 0) Text(Vapor.fmtln("→ {s}", .{refers_to})).fontFamily(mono).font(12, 300, Theme.text_muted).end();
        });
        if (!Overview.read_only) Named(editColumn, .{name}, .pencil_square, "Edit", Vapor.fmtln("Edit {s}", .{name}), .plain);
    });
}

fn Index(a: Answer, row: []const std.json.Value) void {
    const name = text(a.get(row, "name"));
    const kept = flag(a, row, "backs_constraint");
    Row()
        .width(.percent(100))
        .layout(.x_between_center)
        .wrap(.wrap)
        .spacing(12)
        .padding(.xy(0, 12))
        .border(.bottom(1, .palette(.border_color_light)))
        .children({
        Stack()
            .spacing(4)
            .inlineStyle("min-width: 0; flex: 1 1 320px;", .{})
            .children({
            Row().layout(.left_center).wrap(.wrap).spacing(10).children({
                Text(name).fontFamily(mono).font(14, 400, .palette(.text_color)).end();
                Text(Vapor.fmtln("{s} · read {s} times", .{ Overview.bytes(int(a.get(row, "size_bytes"))), Overview.count(int(a.get(row, "scans"))) }))
                    .font(12, 300, Theme.text_muted)
                    .end();
            });
            Text(text(a.get(row, "definition"))).fontFamily(mono).font(12, 300, Theme.text_muted).inlineStyle("overflow-wrap: anywhere;", .{}).end();
        });
        if (kept)
            Text("kept by its constraint").font(12, 300, Theme.text_secondary).end()
        else if (!Overview.read_only)
            DropButton(.index, name);
    });
}

fn Constraint(a: Answer, row: []const std.json.Value) void {
    const name = text(a.get(row, "name"));
    Row()
        .width(.percent(100))
        .layout(.x_between_center)
        .wrap(.wrap)
        .spacing(12)
        .padding(.xy(0, 12))
        .border(.bottom(1, .palette(.border_color_light)))
        .children({
        Stack()
            .spacing(4)
            .inlineStyle("min-width: 0; flex: 1 1 320px;", .{})
            .children({
            Row().layout(.left_center).spacing(10).children({
                Tag(kindLabel(text(a.get(row, "kind"))));
                Text(name).fontFamily(mono).font(14, 400, .palette(.text_color)).inlineStyle("overflow-wrap: anywhere;", .{}).end();
            });
            Text(text(a.get(row, "definition"))).fontFamily(mono).font(12, 300, Theme.text_muted).inlineStyle("overflow-wrap: anywhere;", .{}).end();
        });
        if (!Overview.read_only) DropButton(.constraint, name);
    });
}

fn Line(l: struct { name: []const u8, detail: []const u8, note: []const u8 }) void {
    Stack()
        .width(.percent(100))
        .spacing(4)
        .padding(.xy(0, 12))
        .border(.bottom(1, .palette(.border_color_light)))
        .children({
        Row().layout(.left_center).wrap(.wrap).spacing(10).children({
            Text(l.name).fontFamily(mono).font(14, 400, .palette(.text_color)).end();
            Text(l.note).font(12, 300, Theme.text_muted).end();
        });
        Text(l.detail).fontFamily(mono).font(12, 300, Theme.text_muted).inlineStyle("overflow-wrap: anywhere;", .{}).end();
    });
}

fn DropButton(what: Drop, name: []const u8) void {
    const asking = std.mem.eql(u8, confirming, Vapor.fmtln("{s} {s}", .{ @tagName(what), name }));
    if (asking)
        Action(drop, .{ what, name }, .trash, "Drop? Press again", .danger)
    else
        Named(drop, .{ what, name }, .trash, "Drop", Vapor.fmtln("Drop {s}", .{name}), .danger);
}

// ── Forms ───────────────────────────────────────────────────────────────

const common_types = [_][]const u8{ "text", "integer", "bigint", "boolean", "numeric", "timestamptz", "date", "jsonb", "uuid" };

fn ColumnForm(a: Answer) void {
    _ = a;
    Stack()
        .width(.percent(100))
        .spacing(16)
        .padding(.all(16))
        .border(.thin(.palette(.text_color)))
        .children({
        Text(if (form == .add_column) "Add a column" else Vapor.fmtln("Change {s}", .{before.name})).font(16, 400, .palette(.text_color)).end();
        Stack().width(.percent(100)).spacing(6).children({
            Label("Name");
            Input(&draft_name, "column_name", "Name");
        });
        Stack().width(.percent(100)).spacing(6).children({
            Label("Type");
            Input(&draft_type, "text, varchar(20), numeric(10,2)…", "Type");
            Row().wrap(.wrap).spacing(6).children({
                for (common_types) |t| Choice(setType, .{t}, t, std.mem.eql(u8, draft_type, t));
            });
        });
        Stack().width(.percent(100)).spacing(6).children({
            Label("Default");
            Input(&draft_default, "none, or an expression: now(), 'draft', 0", "Default");
        });
        Stack().width(.percent(100)).spacing(6).children({
            Label("Empty values");
            Row().spacing(6).children({
                Choice(setNullable, .{true}, "nullable", draft_nullable);
                Choice(setNullable, .{false}, "not null", !draft_nullable);
            });
        });
        FormFooter(if (form == .column) before.name else null);
    });
}

fn IndexForm(a: Answer) void {
    Stack()
        .width(.percent(100))
        .spacing(16)
        .padding(.all(16))
        .border(.thin(.palette(.text_color)))
        .children({
        Text("Add an index").font(16, 400, .palette(.text_color)).end();
        Stack().width(.percent(100)).spacing(6).children({
            Label("Columns, in order");
            Row().wrap(.wrap).spacing(6).children({
                for (a.rows) |row| {
                    if (!isKind(a, row, "column")) continue;
                    const name = text(a.get(row, "name"));
                    var at: ?usize = null;
                    for (index_columns.items, 0..) |c, n| {
                        if (std.mem.eql(u8, c, name)) at = n;
                    }
                    Choice(toggleIndexColumn, .{name}, if (at) |n| Vapor.fmtln("{d}. {s}", .{ n + 1, name }) else name, at != null);
                }
            });
        });
        Stack().width(.percent(100)).spacing(6).children({
            Label("Unique");
            Row().spacing(6).children({
                Choice(toggleUnique, .{}, if (index_unique) "unique" else "not unique", index_unique);
            });
        });
        FormFooter(null);
    });
}

fn Label(label: []const u8) void {
    Text(label).font(13, 300, Theme.text_muted).end();
}

fn CreateTableForm() void {
    Stack()
        .width(.percent(100))
        .spacing(16)
        .padding(.all(16))
        .border(.thin(.palette(.text_color)))
        .children({
        Text("New table").font(16, 400, .palette(.text_color)).end();
        Stack().width(.percent(100)).spacing(6).children({
            Label("Name, in public");
            Input(&new_table_name, "gift_cards", "Table name");
        });
        Stack().width(.percent(100)).spacing(10).children({
            Label("Columns: a name, a type (SQL, as written), a default if any");
            for (0..new_count) |i| {
                Row()
                    .width(.percent(100))
                    .layout(.left_center)
                    .wrap(.wrap)
                    .spacing(8)
                    .children({
                    Box().inlineStyle("flex: 1 1 140px; min-width: 0;", .{}).children({
                        Input(&new_columns[i].name, "name", Vapor.fmtln("Column {d} name", .{i + 1}));
                    });
                    Box().inlineStyle("flex: 2 1 220px; min-width: 0;", .{}).children({
                        Input(&new_columns[i].data_type, "text, bigint, jsonb…", Vapor.fmtln("Column {d} type", .{i + 1}));
                    });
                    Box().inlineStyle("flex: 1 1 140px; min-width: 0;", .{}).children({
                        Input(&new_columns[i].default, "no default", Vapor.fmtln("Column {d} default", .{i + 1}));
                    });
                    ChoiceNamed(togglePrimary, .{i}, "key", Vapor.fmtln("Column {d} key", .{i + 1}), new_columns[i].primary);
                    ChoiceNamed(toggleNotNull, .{i}, "not null", Vapor.fmtln("Column {d} not null", .{i + 1}), new_columns[i].not_null or new_columns[i].primary);
                    Named(removeNewColumn, .{i}, .trash, "", Vapor.fmtln("Remove column {d}", .{i + 1}), .plain);
                });
            }
            if (new_count < new_columns.len) Row().children({
                Action(addNewColumn, .{}, .plus, "Add a column", .plain);
            });
        });
        FormFooter(null);
    });
}

/// The SQL, and the buttons: run it, open it in the editor, cancel; for a
/// column, drop it.
fn FormFooter(column: ?[]const u8) void {
    const sql = formSql() catch |err| {
        Text(switch (err) {
            error.NoName => "A column needs a name.",
            error.NoType => "A column needs a type.",
            error.NoColumns => if (form == .create_table) "A table needs a column." else "Choose the columns to index.",
            error.NoTableName => "The table needs a name.",
            else => "This cannot be written as SQL.",
        }).font(13, 300, Theme.text_secondary).end();
        Row().spacing(8).children({
            Action(closeForm, .{}, .x_circle, "Cancel", .plain);
        });
        return;
    };
    if (sql.len == 0)
        Text("Nothing changed yet.").font(13, 300, Theme.text_secondary).end()
    else
        Text(sql)
            .fontFamily(mono)
            .font(12, 400, .palette(.background))
            .background(.palette(.text_color))
            .padding(.xy(12, 10))
            .inlineStyle("white-space: pre-wrap; overflow-wrap: anywhere; width: 100%;", .{})
            .end();
    Row()
        .width(.percent(100))
        .layout(.x_between_center)
        .wrap(.wrap)
        .spacing(8)
        .children({
        if (column) |name| DropButton(.column, name) else Box().end();
        Row().spacing(8).wrap(.wrap).children({
            Action(closeForm, .{}, .x_circle, "Cancel", .plain);
            if (sql.len > 0) {
                Action(openInEditor, .{}, .braces, "Open in editor", .plain);
                Action(runForm, .{}, .check, if (running) "Running…" else "Run", .solid);
            }
        });
    });
}

fn Input(value: *[]const u8, placeholder: []const u8, label: []const u8) void {
    Vapor.TextField(.string)
        .bind(value)
        .placeholder(placeholder)
        .ariaLabel(label)
        .attribute("spellcheck", "false")
        .width(.percent(100))
        .padding(.xy(10, 8))
        .fontFamily(mono)
        .font(13, 400, .palette(.text_color))
        .background(.transparent)
        .border(.thin(.palette(.border_color_light)))
        .end();
}

fn Choice(comptime f: anytype, args: anytype, label: []const u8, chosen: bool) void {
    ChoiceNamed(f, args, label, label, chosen);
}

/// `Choice`, named `aria` where several say the same.
fn ChoiceNamed(comptime f: anytype, args: anytype, label: []const u8, aria: []const u8, chosen: bool) void {
    Button(f, args)
        .ariaLabel(aria)
        .padding(.xy(10, 5))
        .pointer()
        .background(if (chosen) .palette(.text_color) else .transparent)
        .textColor(if (chosen) .palette(.background) else .palette(.text_color))
        .border(.thin(.palette(.border_color_light)))
        .children({
        Text(label).fontFamily(mono).font(12, 400, null).end();
    });
}

const Look = enum { solid, plain, danger };

fn Action(comptime f: anytype, args: anytype, icon: Vapor.IconTokens, label: []const u8, look: Look) void {
    Named(f, args, icon, label, label, look);
}

/// `Action`, named `aria` for a screen reader where `label` alone would
/// not say what it acts on.
fn Named(comptime f: anytype, args: anytype, icon: Vapor.IconTokens, label: []const u8, aria: []const u8, look: Look) void {
    const color: Vapor.Types.Color = if (look == .danger) .palette(.danger) else .palette(.text_color);
    Button(f, args)
        .ariaLabel(aria)
        .layout(.center)
        .spacing(6)
        .padding(.xy(10, 6))
        .pointer()
        .background(if (look == .solid) color else .transparent)
        .textColor(if (look == .solid) .palette(.background) else color)
        .border(.thin(if (look == .plain) .palette(.border_color_light) else color))
        .children({
        Icon(icon).font(13, 400, null).end();
        Text(label).font(13, 300, null).inlineStyle("white-space: nowrap;", .{}).end();
    });
}
