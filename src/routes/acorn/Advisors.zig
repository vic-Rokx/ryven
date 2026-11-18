//! `/advisors`: what is worth fixing in the database, from
//! `GET /stats/advisors`, the backend's read-only checks of Postgres's
//! catalogs and statistics. Each finding says why it matters and, where
//! there is one, shows the SQL that fixes it, to copy or open in the
//! editor. Nothing here runs it.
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
const mono = "IBM Plex Mono,monospace";

var findings: Overview.Section = .{ .path = "/stats/advisors" };

/// The levels the backend gives a finding, most urgent first; `all` shows
/// every one.
const Level = enum {
    all,
    critical,
    warning,
    info,
};

var shown: Level = .all;

pub fn init() void {
    findings.arena = .init(Vapor.lib.allocator_global);
    Vapor.Page(.{ .route = "/advisors" }, render, null);
}

/// Asks again: on opening the page, and from its button. The checks read
/// the catalogs, so they run when asked, not on a timer.
fn check() void {
    Vapor.fetch(backend.url(findings.path), .{
        .method = .GET,
        .use_credentials = true,
    }).handle(Overview.Section.take, .{&findings});
}

fn show(level: Level) void {
    shown = level;
}

fn copy(sql: []const u8) void {
    Vapor.Clipboard.copy(sql);
    Toast.success(.{ .title = "Copied", .description = "The fix is on the clipboard" });
}

fn openInEditor(sql: []const u8) void {
    QueryStore.addQueryWith(sql);
    Vapor.navigate("/sql_editor");
}

fn levelOf(a: Answer, row: []const std.json.Value) Level {
    return std.meta.stringToEnum(Level, text(a.get(row, "level"))) orelse .info;
}

pub fn render() void {
    Stack()
        .onMount(check, .{})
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
                Overview.Heading("Advisors");
                Text("Read-only checks of the catalogs and statistics. A fix is shown, never run: open it in the editor to read it first.")
                    .font(14, 300, Theme.text_muted)
                    .end();
            });
            Button(check, .{})
                .ariaLabel("Check again")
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
                Text("Check again").font(14, 300, null).end();
            });
        });
        switch (findings.state) {
            .loading => Text("Checking…").font(14, 300, Theme.text_secondary).end(),
            .failed => |f| Overview.Problem(f.message),
            .ready => |a| Findings(a),
        }
        Vapor.Spacer(64).end();
    });
}

fn Findings(a: Answer) void {
    var counts = std.enums.EnumArray(Level, usize).initFill(0);
    for (a.rows) |row| counts.getPtr(levelOf(a, row)).* += 1;
    counts.set(.all, a.rows.len);

    if (a.rows.len == 0) {
        Row()
            .spacing(12)
            .layout(.left_center)
            .children({
            Icon(.check_circle).font(20, 300, .palette(.text_color)).end();
            Text("Nothing to fix: every check passed.").font(16, 300, .palette(.text_color)).end();
        });
        return;
    }

    Row()
        .spacing(16)
        .wrap(.wrap)
        .children({
        for (std.enums.values(Level)) |level| {
            Button(show, .{level})
                .pointer()
                .background(.transparent)
                .padding(.all(0))
                .children({
                Text(Vapor.fmtln("[{s} {d}]", .{ @tagName(level), counts.get(level) }))
                    .fontFamily(mono)
                    .font(15, 300, if (level == shown) .palette(.text_color) else Theme.text_secondary)
                    .end();
            });
        }
    });

    Stack()
        .width(.percent(100))
        .spacing(28)
        .children({
        for (a.rows) |row| {
            if (shown != .all and levelOf(a, row) != shown) continue;
            Finding(a, row);
        }
    });
}

/// A finding, open under a rule, as the Overview's sections are: red
/// when it is critical.
fn Finding(a: Answer, row: []const std.json.Value) void {
    const fix = text(a.get(row, "fix"));
    Stack()
        .width(.percent(100))
        .padding(.{ .top = 16 })
        .spacing(12)
        .border(.sharp(.{ .top = 1 }, if (levelOf(a, row) == .critical) .palette(.danger) else .palette(.border_color_light)))
        .children({
        Row()
            .layout(.left_center)
            .wrap(.wrap)
            .spacing(12)
            .children({
            LevelTag(levelOf(a, row));
            Text(text(a.get(row, "title"))).font(18, 300, .palette(.text_color)).end();
            Text(text(a.get(row, "object")))
                .fontFamily(mono)
                .font(13, 300, Theme.text_muted)
                .inlineStyle("overflow-wrap: anywhere;", .{})
                .end();
        });
        Text(text(a.get(row, "detail")))
            .font(14, 300, .palette(.text_color))
            .inlineStyle("line-height: 1.5;", .{})
            .end();
        if (fix.len > 0) Fix(fix);
    });
}

/// The level as a solid tag: critical in the danger red, a warning in
/// the theme's accent, information in outline.
fn LevelTag(level: Level) void {
    const fill: Vapor.Types.Color = switch (level) {
        .critical => .palette(.danger),
        .warning => .palette(.tint),
        else => .transparent,
    };
    Text(@tagName(level))
        .fontFamily(mono)
        .font(11, 400, switch (level) {
            .critical => .white,
            .warning => .palette(.background),
            else => .palette(.text_color),
        })
        .padding(.xy(8, 3))
        .background(fill)
        .border(.thin(if (level == .info) .palette(.border_color_light) else fill))
        .inlineStyle("text-transform: uppercase; letter-spacing: 0.06em;", .{})
        .end();
}

/// The fix, set as code, with buttons to copy it or open it in the editor.
fn Fix(sql: []const u8) void {
    Row()
        .width(.percent(100))
        .layout(.left_center)
        .spacing(12)
        .padding(.xy(14, 12))
        .background(.palette(.text_color))
        .responsive(.mobile, .{ .flex_wrap = .wrap })
        .children({
        Box()
            .scroll(.scrollX())
            .inlineStyle("flex: 1 1 auto; min-width: 0;", .{})
            .children({
            Text(sql)
                .fontFamily(mono)
                .font(13, 400, .palette(.background))
                .whiteSpace(.pre)
                .end();
        });
        FixButton(copy, sql, .clipboard, "Copy");
        FixButton(openInEditor, sql, .braces, "Open in editor");
    });
}

fn FixButton(comptime action: fn ([]const u8) void, sql: []const u8, icon: Vapor.IconTokens, label: []const u8) void {
    Button(action, .{sql})
        .ariaLabel(label)
        .layout(.center)
        .spacing(6)
        .padding(.xy(10, 6))
        .pointer()
        .background(.transparent)
        .border(.thin(.palette(.background)))
        .textColor(.palette(.background))
        .hover(.{ .background = .palette(.background), .text_color = .palette(.text_color) })
        .children({
        Icon(icon).font(13, 400, null).end();
        Text(label).font(13, 300, null).inlineStyle("white-space: nowrap;", .{}).end();
    });
}
