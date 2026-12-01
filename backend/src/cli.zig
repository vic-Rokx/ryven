//! What `ryven` is asked on its command line, and the commands that keep
//! the config file's connections (`add`, `list`, `remove`) and check one
//! (`doctor`). Starting the dashboard is `main`'s.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Settings = @import("Settings.zig");
const catalog = @import("catalog.zig");
const pg = @import("pg_orm").pg;

pub const Command = union(enum) {
    /// `ryven [NAME | DATABASE_URL] [--open]`
    start: struct { target: ?[]const u8 = null, open: bool = false },
    /// `ryven doctor [NAME | DATABASE_URL]`
    doctor: ?[]const u8,
    /// `ryven add NAME DATABASE_URL [--read-only] [--no-check]`
    add: struct { name: []const u8, url: []const u8, read_only: bool = false, check: bool = true },
    /// `ryven list`
    list,
    /// `ryven remove NAME`
    remove: []const u8,
    /// `ryven help`, `-h`, `--help`
    help,
};

/// The words that are commands, so no connection can be named one.
pub const reserved = [_][]const u8{ "add", "list", "remove", "doctor", "help" };

/// `args` without the program's name.
pub fn parse(args: []const []const u8) error{Usage}!Command {
    var positional: [3][]const u8 = undefined;
    var count: usize = 0;
    var open = false;
    var read_only = false;
    var check = true;
    for (args) |arg| {
        if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) return .help;
        if (std.mem.eql(u8, arg, "--open")) {
            open = true;
        } else if (std.mem.eql(u8, arg, "--read-only")) {
            read_only = true;
        } else if (std.mem.eql(u8, arg, "--no-check")) {
            check = false;
        } else if (std.mem.startsWith(u8, arg, "-")) {
            return error.Usage;
        } else {
            if (count == positional.len) return error.Usage;
            positional[count] = arg;
            count += 1;
        }
    }
    const words = positional[0..count];
    const command: Command = if (count == 0)
        .{ .start = .{} }
    else if (std.mem.eql(u8, words[0], "help") and count == 1)
        .help
    else if (std.mem.eql(u8, words[0], "list") and count == 1)
        .list
    else if (std.mem.eql(u8, words[0], "remove") and count == 2)
        .{ .remove = words[1] }
    else if (std.mem.eql(u8, words[0], "doctor") and count <= 2)
        .{ .doctor = if (count == 2) words[1] else null }
    else if (std.mem.eql(u8, words[0], "add") and count == 3)
        .{ .add = .{ .name = words[1], .url = words[2], .read_only = read_only, .check = check } }
    else if (count == 1 and !isReserved(words[0]))
        .{ .start = .{ .target = words[0] } }
    else
        return error.Usage;
    // Each flag only where it means something.
    if (open and command != .start) return error.Usage;
    if ((read_only or !check) and command != .add) return error.Usage;
    if (command == .start) return .{ .start = .{ .target = command.start.target, .open = open } };
    return command;
}

fn isReserved(word: []const u8) bool {
    for (reserved) |r| if (std.mem.eql(u8, r, word)) return true;
    return false;
}

/// Whether `target` is a database's URL rather than a connection's name.
pub fn isUrl(target: []const u8) bool {
    return std.mem.indexOf(u8, target, "://") != null;
}

pub fn usage(out: *Io.Writer, program: []const u8, path: ?[]const u8, names: []const u8) Io.Writer.Error!void {
    try out.print(
        \\usage:
        \\  {0s} [NAME | DATABASE_URL] [--open]
        \\      Start the dashboard on a database kept by name, or on a URL; --open opens it in the browser.
        \\  {0s} add NAME DATABASE_URL [--read-only] [--no-check]
        \\      Keep a database by name, once ryven connects to it.
        \\  {0s} list
        \\      The databases kept.
        \\  {0s} remove NAME
        \\      Forget one.
        \\  {0s} doctor [NAME | DATABASE_URL]
        \\      What ryven can and cannot see of a database, and how to fix it.
        \\
        \\The databases kept are in {1s}{2s}{3s}.
        \\Every setting, there, in .env or in the environment: https://github.com/vic-Rokx/ryven/blob/main/backend/.env.example
        \\
    , .{
        program,
        path orelse "~/.config/ryven/config",
        if (names.len > 0) ": " else "",
        names,
    });
}

/// `url` without its password, to be shown.
pub fn redacted(allocator: std.mem.Allocator, url: []const u8) ![]const u8 {
    const scheme_end = (std.mem.indexOf(u8, url, "://") orelse return url) + 3;
    const authority_end = scheme_end + (std.mem.indexOfAny(u8, url[scheme_end..], "/?") orelse url.len - scheme_end);
    const at = scheme_end + (std.mem.lastIndexOfScalar(u8, url[scheme_end..authority_end], '@') orelse return url);
    const colon = scheme_end + (std.mem.indexOfScalar(u8, url[scheme_end..at], ':') orelse return url);
    return std.mem.concat(allocator, u8, &.{ url[0..colon], url[at..] });
}

/// `ryven list`: each connection, its database without the password, and
/// whether it is read-only.
pub fn list(out: *Io.Writer, arena: std.mem.Allocator, config: ?Settings.Config, path: ?[]const u8) !void {
    const p = path orelse "~/.config/ryven/config";
    const c = config orelse {
        try out.print("No databases kept yet. Keep one with: ryven add NAME postgres://...\n(they go in {s})\n", .{p});
        return;
    };
    const names = try c.names(arena);
    if (names.len == 0) {
        try out.print("No databases kept in {s} yet. Keep one with: ryven add NAME postgres://...\n", .{p});
        return;
    }
    var width: usize = 0;
    for (names) |name| width = @max(width, name.len);
    for (names) |name| {
        const url = try c.get(name, "DATABASE_URL") orelse "(no DATABASE_URL)";
        const read_only = if (try c.get(name, "READ_ONLY")) |v| std.mem.eql(u8, v, "1") or std.ascii.eqlIgnoreCase(v, "true") else false;
        try out.print("{s}", .{name});
        try out.splatByteAll(' ', width - name.len + 2);
        try out.print("{s}{s}\n", .{ try redacted(arena, url), if (read_only) "  (read-only)" else "" });
    }
    try out.print("\nin {s}; start one with: ryven NAME\n", .{p});
}

/// Writes the config file whole, readable by its owner alone: it holds
/// passwords. Through a new file renamed over the old, so a failed write
/// leaves the old one.
pub fn writeConfig(io: Io, path: []const u8, contents: []const u8) !void {
    const cwd = Io.Dir.cwd();
    if (std.fs.path.dirname(path)) |dir| try cwd.createDirPath(io, dir);
    const Permissions = Io.File.Permissions;
    const owner_only: Permissions = if (@hasDecl(Permissions, "fromMode")) .fromMode(0o600) else .default_file;
    var file = try cwd.createFileAtomic(io, path, .{ .permissions = owner_only, .replace = true });
    defer file.deinit(io);
    try file.file.writeStreamingAll(io, contents);
    try file.replace(io);
}

/// What could not be opened, said so it can be fixed. Not the URL: it
/// carries the password.
pub fn openHint(err: anyerror) []const u8 {
    return switch (err) {
        error.UnsupportedSSLModeValue => "; sslmode may be disable, require or verify-full",
        error.SSLNotSupportedByServer => "; this Postgres does not take TLS, so drop sslmode",
        error.TlsCertificateNotVerified => "; no root this machine trusts signed the server's certificate: name the CA's file with sslrootcert=/path/to/ca.pem, or use sslmode=require",
        error.CertificateHostMismatch => "; the server's certificate is for another name (verify-full checks the host's name, and cannot check an IP address)",
        error.SSLVerifyPaths => "; the sslrootcert file could not be read",
        error.ConnectionRefused => "; nothing answers at that host and port",
        else => "",
    };
}

/// Opens `url` in the default browser, or says where to.
pub fn openBrowser(io: Io, url: []const u8) void {
    const argv: []const []const u8 = switch (builtin.os.tag) {
        .macos => &.{ "open", url },
        .windows => &.{ "rundll32", "url.dll,FileProtocolHandler", url },
        else => &.{ "xdg-open", url },
    };
    var child = std.process.spawn(io, .{ .argv = argv, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore }) catch {
        std.log.warn("could not open a browser; ryven is at {s}", .{url});
        return;
    };
    _ = child.wait(io) catch {};
}

/// `ryven doctor`: on the database `db` is open on, what ryven needs and
/// whether it has it: the server, TLS, the role's rights for each page,
/// pg_stat_statements, and whether the editor may write. Returns how many
/// things are worth fixing.
pub fn doctor(out: *Io.Writer, arena: std.mem.Allocator, db: *pg.Pool, settings: Settings) !usize {
    var fixes: usize = 0;
    const url = settings.database_url.?;
    try out.print("{s}{s}{s}\n", .{
        settings.connection_name orelse "",
        if (settings.connection_name != null) ": " else "",
        try redacted(arena, url),
    });

    const conn = try db.acquire();
    defer db.release(conn);
    var row = (try conn.row(
        \\SELECT current_setting('server_version'), current_setting('server_version_num')::int,
        \\  pg_is_in_recovery(), current_user::text, current_database()::text,
        \\  (SELECT rolsuper FROM pg_roles WHERE rolname = current_user),
        \\  pg_has_role('pg_monitor', 'MEMBER'),
        \\  pg_has_role('pg_read_all_stats', 'MEMBER'),
        \\  coalesce((SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid()), false),
        \\  coalesce((SELECT version FROM pg_stat_ssl WHERE pid = pg_backend_pid()), ''),
        \\  EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_stat_statements'),
        \\  EXISTS (SELECT 1 FROM pg_available_extensions WHERE name = 'pg_stat_statements')
    , .{})) orelse return error.NoRow;
    // Read whole and closed before the connection's next query.
    errdefer row.deinit() catch {};
    const version = try arena.dupe(u8, try row.get([]const u8, 0));
    const version_num = try row.get(i32, 1);
    const replica = try row.get(bool, 2);
    const user = try arena.dupe(u8, try row.get([]const u8, 3));
    const database = try arena.dupe(u8, try row.get([]const u8, 4));
    const superuser = try row.get(bool, 5);
    const monitor = try row.get(bool, 6);
    const read_all_stats = try row.get(bool, 7);
    const tls = try row.get(bool, 8);
    const tls_version = try arena.dupe(u8, try row.get([]const u8, 9));
    const statements_installed = try row.get(bool, 10);
    const statements_available = try row.get(bool, 11);
    try row.deinit();

    try ok(out, "connected to {s} as {s}: PostgreSQL {s}, {s}", .{ database, user, version, if (replica) "a replica" else "a primary" });
    if (version_num < 130000) {
        fixes += 1;
        try fix(out, "PostgreSQL 13 or later counts the statements' time as ryven reads it; this one's Queries stay empty", .{}, null);
    }

    if (tls) {
        try ok(out, "the connection is encrypted ({s})", .{tls_version});
    } else if (onThisMachine(url)) {
        try ok(out, "unencrypted, which is fine on this machine", .{});
    } else {
        fixes += 1;
        try fix(out, "unencrypted: the password and every row cross the network as they are", .{}, "add ?sslmode=verify-full (or sslmode=require) to the URL");
    }

    if (superuser) {
        try ok(out, "a superuser, so every page sees everything", .{});
    } else if (monitor) {
        try ok(out, "in pg_monitor, so every page sees everything", .{});
    } else {
        fixes += 1;
        try fix(out, "not in pg_monitor: {s}the WAL page cannot size the log", .{if (read_all_stats) "" else "Activity shows only the queries of this role's own sessions, and "}, try std.fmt.allocPrint(arena, "GRANT pg_monitor TO {s};", .{user}));
    }

    if (!statements_installed) {
        fixes += 1;
        try fix(out, "pg_stat_statements is not installed in {s}: the Overview cannot say which statements take the time, and Queries stays empty", .{database}, if (statements_available)
            "shared_preload_libraries = 'pg_stat_statements' in postgresql.conf, a restart, then CREATE EXTENSION pg_stat_statements;"
        else
            "this server does not have it: install Postgres's contrib package, then add it to shared_preload_libraries, restart, and CREATE EXTENSION pg_stat_statements;");
    } else if (conn.row(catalog.tag ++ "SELECT 1 FROM pg_stat_statements LIMIT 1", .{})) |probe| {
        var counted = probe;
        if (counted) |*r| r.deinit() catch {};
        try ok(out, "pg_stat_statements counts the statements' time", .{});
    } else |_| {
        fixes += 1;
        try fix(out, "pg_stat_statements is installed but not loaded, so it counts nothing", .{}, "shared_preload_libraries = 'pg_stat_statements' in postgresql.conf, and a restart");
    }

    if (settings.read_only) {
        try ok(out, "read-only (READ_ONLY=1): the editor and the row editor cannot write", .{});
    } else if (superuser) {
        try note(out, "the editor can write, and as a superuser; a role of its own, or READ_ONLY=1, is safer", .{});
    } else {
        try note(out, "the editor can write, with this role's rights; READ_ONLY=1 stops it", .{});
    }

    try out.print("\n{s}\n", .{if (fixes == 0) "Nothing to fix." else if (fixes == 1) "1 thing to fix." else try std.fmt.allocPrint(arena, "{d} things to fix.", .{fixes})});
    return fixes;
}

fn ok(out: *Io.Writer, comptime fmt: []const u8, args: anytype) !void {
    try out.print("  ok    " ++ fmt ++ "\n", args);
}

fn note(out: *Io.Writer, comptime fmt: []const u8, args: anytype) !void {
    try out.print("  note  " ++ fmt ++ "\n", args);
}

fn fix(out: *Io.Writer, comptime fmt: []const u8, args: anytype, how: ?[]const u8) !void {
    try out.print("  fix   " ++ fmt ++ "\n", args);
    if (how) |h| try out.print("        {s}\n", .{h});
}

/// Whether the URL's host is this machine: loopback, a Unix socket, or none.
fn onThisMachine(url: []const u8) bool {
    const uri = std.Uri.parse(url) catch return false;
    const host = uri.host orelse return true;
    const name = switch (host) {
        inline else => |h| h,
    };
    return name.len == 0 or name[0] == '/' or Settings.isLoopback(name) or std.mem.eql(u8, name, "[::1]");
}

test "the command line: a database to start, or a command" {
    const t = std.testing;
    try t.expectEqualDeep(Command{ .start = .{} }, try parse(&.{}));
    try t.expectEqualDeep(Command{ .start = .{ .target = "staging", .open = true } }, try parse(&.{ "staging", "--open" }));
    try t.expectEqualDeep(Command{ .start = .{ .target = "postgres://x/app" } }, try parse(&.{"postgres://x/app"}));
    try t.expectEqualDeep(Command.help, try parse(&.{ "staging", "-h" }));
    try t.expectEqualDeep(Command.list, try parse(&.{"list"}));
    try t.expectEqualDeep(Command{ .remove = "staging" }, try parse(&.{ "remove", "staging" }));
    try t.expectEqualDeep(Command{ .doctor = null }, try parse(&.{"doctor"}));
    try t.expectEqualDeep(Command{ .doctor = "staging" }, try parse(&.{ "doctor", "staging" }));
    try t.expectEqualDeep(Command{ .add = .{ .name = "prod", .url = "postgres://x/app", .read_only = true, .check = false } }, try parse(&.{ "add", "--read-only", "prod", "postgres://x/app", "--no-check" }));
    for ([_][]const []const u8{
        &.{ "a", "b" },              &.{"remove"},        &.{ "list", "x" },
        &.{"add"},                   &.{ "add", "prod" }, &.{ "doctor", "--open" },
        &.{ "list", "--read-only" }, &.{"--verbose"},     &.{ "staging", "--no-check" },
    }) |args| try t.expectError(error.Usage, parse(args));
}

test "a URL is shown without its password" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("postgres://reader@db.example.com/app", try redacted(a, "postgres://reader:se:cret@db.example.com/app"));
    try std.testing.expectEqualStrings("postgres://reader@db/app", try redacted(a, "postgres://reader@db/app"));
    try std.testing.expectEqualStrings("postgres://db:5432/app", try redacted(a, "postgres://db:5432/app"));
}

test "on this machine: loopback, a socket, or no host" {
    try std.testing.expect(onThisMachine("postgres://u@127.0.0.1:5432/app"));
    try std.testing.expect(onThisMachine("postgres://u@localhost/app"));
    try std.testing.expect(!onThisMachine("postgres://u@db.example.com/app"));
}
