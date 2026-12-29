//! Where Ryven.app asks which database to show, before its server starts.
const std = @import("std");
const Vapor = @import("vapor");
const Server = @import("Server.zig");
const Box = Vapor.Box;
const Button = Vapor.Button;
const Icon = Vapor.Icon;
const Row = Vapor.Row;
const Stack = Vapor.Stack;
const Text = Vapor.Text;

var url: []const u8 = "";
var hint: []const u8 = "";
var kept: []const []const u8 = &.{};

pub fn init() void {
    Vapor.Page(.{ .route = "/connect" }, render, null);
    kept = Server.names(Vapor.arena(.persist));
}

fn connect() void {
    const given = std.mem.trim(u8, url, " \t\r\n");
    hint = "";
    if (!std.mem.startsWith(u8, given, "postgres://") and !std.mem.startsWith(u8, given, "postgresql://")) {
        hint = "A database's URL starts with postgres://";
        return;
    }
    Server.start(.{ .url = Vapor.persist.dupe(given) });
}

fn submitted(event: *Vapor.Event) void {
    event.preventDefault();
    connect();
}

fn useKept(index: usize) void {
    hint = "";
    Server.start(.{ .named = kept[index] });
}

fn useKeptUrl() void {
    hint = "";
    Server.start(.kept_url);
}

fn render() void {
    Stack().size(.full).center().children({
        Stack().width(.px(560)).layout(.top_left).spacing(20).children({
            Text("ryven").fontFamily("Bruno Ace").font(44, 100, .palette(.text_color)).end();
            if (Server.phase == .starting) starting() else asking();
        });
    });
}

fn starting() void {
    Text("Connecting…").font(18, 300, .palette(.text_color)).end();
    action("Cancel", .x_lg, Server.cancel, .{});
}

fn asking() void {
    Text("Which Postgres database do you want to see?").font(18, 300, .palette(.text_color)).end();
    const wrong = if (hint.len > 0) hint else Server.problem;
    if (wrong.len > 0) Row().width(.percent(100)).spacing(8).layout(.left_center).children({
        Icon(.exclamation_circle).font(16, 400, .palette(.tint)).end();
        Text(wrong).width(.grow).font(14, 400, .palette(.text_color)).end();
    });
    Vapor.Form(submitted, .{}).width(.percent(100)).children({
        Row().width(.percent(100)).spacing(8).children({
            Vapor.TextField(.string)
                .bind(&url)
                .id("database-url")
                .ariaLabel("Database URL")
                .placeholder("postgres://user:password@host:5432/database")
                .fontFamily("IBM Plex Mono,monospace")
                .font(13, 400, .palette(.text_color))
                .background(.transparent)
                .border(.thin(.palette(.text_color)))
                .padding(.horizontal(12))
                .height(.px(40))
                .width(.grow)
                .end();
            action("Connect", .arrow_right, connect, .{});
        });
    });
    Text("The URL is kept in your Mac's keychain.").font(12, 300, .palette(.text_muted)).end();
    if (Server.hasKeptUrl()) action("Use the URL in the keychain", .database, useKeptUrl, .{});
    if (kept.len > 0) {
        Text("Or one you kept with ryven add:").font(14, 300, .palette(.text_color)).end();
        for (kept, 0..) |name, i| action(name, .database, useKept, .{i});
    }
}

fn action(label: []const u8, icon: Vapor.IconTokens, comptime run: anytype, args: anytype) void {
    Button(run, args)
        .ariaLabel(label)
        .background(.palette(.background))
        .border(.thin(.palette(.text_color)))
        .height(.px(40))
        .padding(.horizontal(14))
        .layout(.center)
        .spacing(8)
        .pointer()
        .hover(.{ .background = .palette(.highlight_color) })
        .children({
        Icon(icon).font(15, 400, .palette(.text_color)).end();
        Text(label).font(14, 400, .palette(.text_color)).end();
    });
}
