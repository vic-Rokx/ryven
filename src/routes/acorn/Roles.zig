//! `/roles`: who can reach the database and what each may do, from
//! `GET /stats/roles`: a role's login and rights (superuser, create
//! databases and roles, replication, bypassing row security), the roles
//! it is in, its sessions now, and how many of the `public` tables it can
//! read, write and owns. The role the dashboard connects as is marked; and
//! the SQL for a read-only role to connect as instead, to open in the
//! editor. Nothing here changes a role.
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
const Theme = Overview.Theme;
const Answer = Overview.Answer;
const text = Overview.text;
const int = Overview.int;
const mono = "IBM Plex Mono,monospace";

var roles: Overview.Section = .{ .path = "/stats/roles" };

pub fn init() void {
    roles.arena = .init(Vapor.lib.allocator_global);
    Vapor.Page(.{ .route = "/roles" }, render, null);
}

fn load() void {
    Vapor.fetch(backend.url(roles.path), .{
        .method = .GET,
        .use_credentials = true,
    }).handle(Overview.Section.take, .{&roles});
}

fn flag(a: Answer, row: []const std.json.Value, name: []const u8) bool {
    const v = a.get(row, name);
    return v == .bool and v.bool;
}

/// A role that can read every table and change none, for the dashboard
/// to connect as instead of a superuser.
fn readerSql(database: []const u8) []const u8 {
    return Vapor.fmtln(
        \\CREATE ROLE ryven_reader LOGIN PASSWORD 'change me';
        \\GRANT CONNECT ON DATABASE "{s}" TO ryven_reader;
        \\GRANT USAGE ON SCHEMA public TO ryven_reader;
        \\GRANT SELECT ON ALL TABLES IN SCHEMA public TO ryven_reader;
        \\GRANT pg_read_all_stats TO ryven_reader;
        \\ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO ryven_reader;
    , .{database});
}

fn copy(sql: []const u8) void {
    Vapor.Clipboard.copy(sql);
    Toast.success(.{ .title = "Copied", .description = "The SQL is on the clipboard" });
}

fn openInEditor(sql: []const u8) void {
    QueryStore.addQueryWith(sql);
    Vapor.navigate("/sql_editor");
}

pub fn render() void {
    Stack()
        .onMount(load, .{})
        .width(.percent(100))
        .padding(.all(28))
        .responsive(.mobile, .{ .padding = .all(16) })
        .spacing(32)
        .children({
        Row()
            .width(.percent(100))
            .layout(.x_between_center)
            .wrap(.wrap)
            .spacing(16)
            .children({
            Stack()
                .spacing(8)
                .children({
                Overview.Heading("Roles");
                Text("Who can reach the database, and what each may do in it. Read from Postgres's catalogs; nothing here changes a role.")
                    .font(14, 300, Theme.text_muted)
                    .end();
            });
            Button(load, .{})
                .ariaLabel("Refresh")
                .layout(.center)
                .spacing(8)
                .padding(.xy(14, 8))
                .pointer()
                .background(.transparent)
                .border(.thin(.palette(.text_color)))
                .textColor(.palette(.text_color))
                .hover(.{ .background = .palette(.text_color), .text_color = .palette(.background) })
                .children({
                Icon(.arrow_clockwise).font(14, 400, null).end();
                Text("Refresh").font(14, 300, null).end();
            });
        });
        switch (roles.state) {
            .loading => Text("Loading…").font(14, 300, Theme.text_secondary).end(),
            .failed => |f| Overview.Problem(f.message),
            .ready => |a| Roles(a),
        }
        Vapor.Spacer(64).end();
    });
}

fn Roles(a: Answer) void {
    var database: []const u8 = "";
    var connected_as_super = false;
    for (a.rows) |row| {
        database = text(a.get(row, "database"));
        if (flag(a, row, "is_current") and flag(a, row, "superuser")) connected_as_super = true;
    }
    if (connected_as_super) Reader(database);
    Stack()
        .width(.percent(100))
        .spacing(28)
        .children({
        for (a.rows) |row| Role(a, row);
    });
}

/// The dashboard connects as a superuser: the role to use instead.
/// Open, as the Overview's sections are, under a rule in the tint.
fn Reader(database: []const u8) void {
    const sql = readerSql(database);
    Stack()
        .width(.percent(100))
        .spacing(14)
        .padding(.{ .top = 16 })
        .border(.sharp(.{ .top = 2 }, .palette(.tint)))
        .children({
        Row()
            .layout(.left_center)
            .spacing(8)
            .children({
            Icon(.shield_check).font(18, 400, .palette(.tint)).end();
            Text("The dashboard connects as a superuser").font(18, 300, .palette(.text_color)).end();
        });
        Text("Anything typed in the SQL editor runs with every right. A role of its own that can only read is safer: create it, give it a password, and put it in DATABASE_URL. With it the dashboard shows everything, and can change nothing.")
            .font(14, 300, Theme.text_muted)
            .end();
        Text(sql)
            .fontFamily(mono)
            .font(12, 400, .palette(.background))
            .background(.palette(.text_color))
            .padding(.xy(14, 12))
            .whiteSpace(.pre)
            .inlineStyle("overflow-x: auto; width: 100%;", .{})
            .end();
        Row()
            .wrap(.wrap)
            .spacing(8)
            .children({
            Action(copy, .{sql}, .clipboard, "Copy");
            Action(openInEditor, .{sql}, .braces, "Open in editor");
        });
    });
}

fn Tag(label: []const u8, loud: bool) void {
    Text(label)
        .fontFamily(mono)
        .font(11, 400, if (loud) .white else .palette(.text_color))
        .padding(.xy(8, 3))
        .background(if (loud) .palette(.danger) else .transparent)
        .border(.thin(if (loud) .palette(.danger) else .palette(.border_color_light)))
        .inlineStyle("text-transform: uppercase; letter-spacing: 0.06em; white-space: nowrap;", .{})
        .end();
}

/// A role, open under a rule: dark for the one the dashboard connects
/// as, faint for the rest.
fn Role(a: Answer, row: []const std.json.Value) void {
    const name = text(a.get(row, "name"));
    const tables = int(a.get(row, "tables")) orelse 0;
    const member_of = text(a.get(row, "member_of"));
    const valid_until = text(a.get(row, "valid_until"));
    const limit = int(a.get(row, "connection_limit")) orelse -1;
    Stack()
        .width(.percent(100))
        .padding(.{ .top = 16 })
        .spacing(14)
        .border(.sharp(.{ .top = 1 }, if (flag(a, row, "is_current")) .palette(.text_color) else .palette(.border_color_light)))
        .children({
        Row()
            .width(.percent(100))
            .layout(.left_center)
            .wrap(.wrap)
            .spacing(10)
            .children({
            Text(name).fontFamily(mono).font(16, 400, .palette(.text_color)).inlineStyle("overflow-wrap: anywhere;", .{}).end();
            if (flag(a, row, "is_current")) Tag("the dashboard", false);
            Tag(if (flag(a, row, "can_login")) "logs in" else "a group", false);
            if (flag(a, row, "superuser")) Tag("superuser", true);
            if (flag(a, row, "create_role")) Tag("creates roles", false);
            if (flag(a, row, "create_db")) Tag("creates databases", false);
            if (flag(a, row, "replication")) Tag("replication", false);
            if (flag(a, row, "bypass_rls")) Tag("bypasses row security", false);
            if (flag(a, row, "can_login") and !flag(a, row, "can_connect")) Tag("may not connect here", false);
        });
        Row()
            .width(.percent(100))
            .wrap(.wrap)
            .spacing(28)
            .responsive(.mobile, .{ .spacing = 16 })
            .children({
            Figure("Reads", Vapor.fmtln("{d} of {d} tables", .{ int(a.get(row, "tables_read")) orelse 0, tables }));
            Figure("Writes", Vapor.fmtln("{d} of {d}", .{ int(a.get(row, "tables_written")) orelse 0, tables }));
            Figure("Owns", Overview.count(int(a.get(row, "tables_owned"))));
            Figure("Sessions now", Overview.count(int(a.get(row, "sessions"))));
            Figure("Connection limit", if (limit < 0) "none" else Vapor.fmtln("{d}", .{limit}));
            if (valid_until.len > 0) Figure("Password valid until", valid_until);
        });
        if (member_of.len > 0) Text(Vapor.fmtln("In {s}", .{member_of}))
            .font(13, 300, Theme.text_muted)
            .inlineStyle("overflow-wrap: anywhere;", .{})
            .end();
    });
}

fn Figure(label: []const u8, value: []const u8) void {
    Stack()
        .spacing(2)
        .children({
        Text(label).font(12, 300, Theme.text_muted).end();
        Text(value).fontFamily(mono).font(15, 300, .palette(.text_color)).end();
    });
}

fn Action(comptime action: anytype, args: anytype, icon: Vapor.IconTokens, label: []const u8) void {
    Button(action, args)
        .ariaLabel(label)
        .layout(.center)
        .spacing(6)
        .padding(.xy(10, 6))
        .pointer()
        .background(.transparent)
        .border(.thin(.palette(.border_color_light)))
        .textColor(.palette(.text_color))
        .hover(.{ .background = .palette(.text_color), .text_color = .palette(.background) })
        .children({
        Icon(icon).font(13, 400, null).end();
        Text(label).font(13, 300, null).inlineStyle("white-space: nowrap;", .{}).end();
    });
}
