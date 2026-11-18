//! `/extensions`: what Postgres can be extended with here, from
//! `GET /stats/extensions`: the installed ones first, with their version
//! and schema, then every one this server has. Each says what it is, what
//! it needs, and whether the role the dashboard connects as may make it.
//! Enable runs `CREATE EXTENSION … CASCADE` (with what it needs), Update
//! `ALTER EXTENSION … UPDATE`, and Remove, on a second press, `DROP
//! EXTENSION` (refused while something uses it), through /sql_raw. Read-only
//! (READ_ONLY=1), the list is all there is.
const std = @import("std");
const Vapor = @import("vapor");
const Text = Vapor.Text;
const Row = Vapor.Row;
const Stack = Vapor.Stack;
const Icon = Vapor.Icon;
const Button = Vapor.Button;
const Toast = @import("opaque-ui").Toast;
const backend = @import("../backend.zig");
const Overview = @import("Overview.zig");
const sql_edit = @import("sql_edit.zig");
const Theme = Overview.Theme;
const Answer = Overview.Answer;
const text = Overview.text;
const mono = "IBM Plex Mono,monospace";

var extensions: Overview.Section = .{ .path = "/stats/extensions" };

const Filter = enum { installed, available, all };
var shown: Filter = .installed;
var search: []const u8 = "";
/// The extension a first Remove press asked about.
var confirming: []const u8 = "";
/// The change sent, until Postgres answers.
var running: ?struct { change: sql_edit.ExtensionChange, name: []const u8 } = null;

pub fn init() void {
    extensions.arena = .init(Vapor.lib.allocator_global);
    Vapor.Page(.{ .route = "/extensions" }, render, null);
}

fn mount() void {
    Overview.loadConnection();
    load();
}

fn load() void {
    confirming = "";
    Vapor.fetch(backend.url(extensions.path), .{
        .method = .GET,
        .use_credentials = true,
    }).handle(Overview.Section.take, .{&extensions});
}

fn show(filter: Filter) void {
    shown = filter;
}

fn flag(a: Answer, row: []const std.json.Value, name: []const u8) bool {
    const v = a.get(row, name);
    return v == .bool and v.bool;
}

/// Neither is the user's to remove: Postgres's own language, and the
/// statistics the Queries page reads.
fn kept(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "plpgsql")) return "Postgres's own";
    if (std.mem.eql(u8, name, "pg_stat_statements")) return "The Queries page reads it";
    return null;
}

fn change(what: sql_edit.ExtensionChange, name: []const u8) void {
    if (running != null) return;
    if (what == .drop and !std.mem.eql(u8, confirming, name)) {
        confirming = Vapor.persist.dupe(name);
        return;
    }
    confirming = "";
    const sql = sql_edit.extension(Vapor.arena(.frame), what, name) catch return;
    running = .{ .change = what, .name = Vapor.persist.dupe(name) };
    Vapor.fetch(backend.url("/sql_raw"), .{
        .method = .POST,
        .use_credentials = true,
        .body = sql,
    }).handle(changed, .{});
}

fn changed(result: Vapor.Fetch.Result) void {
    const done = running orelse return;
    running = null;
    switch (result) {
        .ok => {
            Toast.success(.{ .title = "Done", .description = Vapor.fmtln("{s} was {s}", .{ done.name, switch (done.change) {
                .create => "enabled",
                .update => "updated",
                .drop => "removed",
            } }) });
            load();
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

pub fn render() void {
    Stack()
        .onMount(mount, .{})
        .width(.percent(100))
        .padding(.all(28))
        .responsive(.mobile, .{ .padding = .all(16) })
        .spacing(24)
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
                Overview.Heading("Extensions");
                Text("What Postgres can be extended with on this server: the installed ones first, then every one it has.")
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
        if (Overview.read_only) Text("The dashboard is read-only (READ_ONLY=1): the extensions can be read here, not changed.")
            .font(13, 300, Theme.text_muted)
            .end();
        switch (extensions.state) {
            .loading => Text("Loading…").font(14, 300, Theme.text_secondary).end(),
            .failed => |f| Overview.Problem(f.message),
            .ready => |a| List(a),
        }
        Vapor.Spacer(64).end();
    });
}

fn matches(a: Answer, row: []const std.json.Value) bool {
    const installed = flag(a, row, "installed");
    switch (shown) {
        .installed => if (!installed) return false,
        .available => if (installed) return false,
        .all => {},
    }
    const needle = std.mem.trim(u8, search, " \t\r\n");
    if (needle.len == 0) return true;
    return std.ascii.indexOfIgnoreCase(text(a.get(row, "name")), needle) != null or
        std.ascii.indexOfIgnoreCase(text(a.get(row, "comment")), needle) != null;
}

fn List(a: Answer) void {
    var installed: usize = 0;
    var count: usize = 0;
    for (a.rows) |row| {
        if (flag(a, row, "installed")) installed += 1;
        if (matches(a, row)) count += 1;
    }
    Row()
        .width(.percent(100))
        .layout(.left_center)
        .wrap(.wrap)
        .spacing(8)
        .children({
        Choice(.installed, Vapor.fmtln("installed {d}", .{installed}));
        Choice(.available, Vapor.fmtln("available {d}", .{a.rows.len - installed}));
        Choice(.all, Vapor.fmtln("all {d}", .{a.rows.len}));
        Vapor.TextField(.string)
            .bind(&search)
            .placeholder("Search by name or what it does")
            .ariaLabel("Search extensions")
            .attribute("spellcheck", "false")
            .padding(.xy(10, 6))
            .fontFamily(mono)
            .font(13, 400, .palette(.text_color))
            .background(.transparent)
            .border(.thin(.palette(.border_color_light)))
            .inlineStyle("flex: 1 1 220px; min-width: 0;", .{})
            .end();
    });
    if (count == 0) {
        Text(if (search.len > 0) "No extension matches." else switch (shown) {
            .installed => "None installed.",
            .available => "Every extension here is installed.",
            .all => "This server has no extensions.",
        }).font(14, 300, Theme.text_muted).end();
        return;
    }
    // Open, as the Overview's tables are: under a rule, a hairline
    // between each.
    Stack()
        .width(.percent(100))
        .border(.sharp(.{ .top = 1 }, .palette(.text_color)))
        .children({
        for (a.rows) |row| if (matches(a, row)) Extension(a, row);
    });
}

fn Choice(filter: Filter, label: []const u8) void {
    const chosen = shown == filter;
    Button(show, .{filter})
        .ariaLabel(@tagName(filter))
        .attribute("aria-pressed", if (chosen) "true" else "false")
        .padding(.xy(10, 5))
        .pointer()
        .background(if (chosen) .palette(.text_color) else .transparent)
        .textColor(if (chosen) .palette(.background) else .palette(.text_color))
        .border(.thin(.palette(.border_color_light)))
        .children({
        Text(label).fontFamily(mono).font(12, 400, null).end();
    });
}

fn Extension(a: Answer, row: []const std.json.Value) void {
    const name = text(a.get(row, "name"));
    const installed = flag(a, row, "installed");
    const newest = text(a.get(row, "default_version"));
    const version = text(a.get(row, "installed_version"));
    const requires = text(a.get(row, "requires"));
    const required_by = text(a.get(row, "required_by"));
    const comment = text(a.get(row, "comment"));
    const outdated = installed and newest.len > 0 and !std.mem.eql(u8, newest, version);
    Stack()
        .width(.percent(100))
        .padding(.xy(0, 16))
        .spacing(8)
        .border(.bottom(1, .palette(.border_color_light)))
        .children({
        Row()
            .width(.percent(100))
            .layout(.x_between_center)
            .wrap(.wrap)
            .spacing(10)
            .children({
            Row()
                .layout(.left_center)
                .wrap(.wrap)
                .spacing(10)
                .children({
                Text(name).fontFamily(mono).font(15, 400, .palette(.text_color)).inlineStyle("overflow-wrap: anywhere;", .{}).end();
                Text(if (installed) version else newest).fontFamily(mono).font(12, 300, Theme.text_muted).end();
                if (installed) Tag(Vapor.fmtln("in {s}", .{text(a.get(row, "schema"))}));
                if (outdated) Tag(Vapor.fmtln("{s} available", .{newest}));
                if (!installed and flag(a, row, "trusted")) Tag("trusted");
                if (!installed and !flag(a, row, "trusted") and flag(a, row, "needs_superuser")) Tag("needs a superuser");
            });
            if (!Overview.read_only) Actions(a, row, name, installed, outdated);
        });
        if (comment.len > 0) Text(comment).font(13, 300, Theme.text_muted).end();
        if (requires.len > 0) Text(Vapor.fmtln("Needs {s}", .{requires})).font(12, 300, Theme.text_muted).end();
        if (required_by.len > 0) Text(Vapor.fmtln("{s} needs it", .{required_by})).font(12, 300, Theme.text_muted).end();
    });
}

fn Actions(a: Answer, row: []const std.json.Value, name: []const u8, installed: bool, outdated: bool) void {
    const busy = if (running) |r| std.mem.eql(u8, r.name, name) else false;
    Row()
        .layout(.right_center)
        .spacing(8)
        .children({
        if (busy) {
            Text("Running…").font(13, 300, Theme.text_muted).end();
        } else if (!installed) {
            if (flag(a, row, "can_create"))
                Action(.create, name, .plus, "Enable", .solid)
            else
                Text("The dashboard's role may not make it").font(12, 300, Theme.text_muted).end();
        } else {
            if (outdated and flag(a, row, "can_drop")) Action(.update, name, .arrow_up, "Update", .plain);
            if (kept(name)) |why|
                Text(why).font(12, 300, Theme.text_muted).end()
            else if (flag(a, row, "can_drop"))
                Action(.drop, name, .trash, if (std.mem.eql(u8, confirming, name)) "Remove? Press again" else "Remove", .danger);
        }
    });
}

const Look = enum { plain, solid, danger };

fn Action(what: sql_edit.ExtensionChange, name: []const u8, icon: Vapor.IconTokens, label: []const u8, look: Look) void {
    const color: Vapor.Types.Color = if (look == .danger) .palette(.danger) else .palette(.text_color);
    Button(change, .{ what, name })
        .ariaLabel(Vapor.fmtln("{s} {s}", .{ label, name }))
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

fn Tag(label: []const u8) void {
    Text(label)
        .fontFamily(mono)
        .font(11, 400, .palette(.text_color))
        .padding(.xy(8, 3))
        .border(.thin(.palette(.border_color_light)))
        .inlineStyle("text-transform: uppercase; letter-spacing: 0.06em; white-space: nowrap;", .{})
        .end();
}
