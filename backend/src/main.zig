const std = @import("std");
const app = @import("app.zig");
const Settings = @import("Settings.zig");
const pg = @import("pg_orm").pg;
const cli = @import("cli.zig");

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const arena = init.arena.allocator();
    const env = init.environ_map;
    // `ryven postgres://...`: the database to show, as DATABASE_URL would;
    // `ryven staging`: the config file's connection of that name; or a
    // command (`cli.Command`).
    const args = try init.minimal.args.toSlice(arena);
    const program = std.fs.path.basename(args[0]);
    const parsed = cli.parse(args[1..]);
    const config_path = configPath(arena, env) catch null;
    // Only to start: `add` writes the file RYVEN_CONFIG names, so it need
    // not be there yet, and the others say there is none.
    const starting = if (parsed) |c| c == .start or c == .doctor else |_| false;
    const config: ?Settings.Config = try readConfig(io, arena, env, config_path, starting);
    var stdout_buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(io, &stdout_buffer);
    const out = &stdout.interface;
    defer out.flush() catch {};
    const command = parsed catch {
        var stderr_buffer: [1024]u8 = undefined;
        var stderr = std.Io.File.stderr().writerStreaming(io, &stderr_buffer);
        cli.usage(&stderr.interface, program, config_path, if (config) |c| joinedNames(arena, c) else "") catch {};
        stderr.interface.flush() catch {};
        std.process.exit(2);
    };
    const target: ?[]const u8 = switch (command) {
        .help => return cli.usage(out, program, config_path, if (config) |c| joinedNames(arena, c) else ""),
        .version => return out.print("ryven {s}\n", .{cli.version}),
        .upgrade => {
            const upgraded = try cli.upgrade(io, arena, env, out);
            out.flush() catch {};
            if (!upgraded) std.process.exit(1);
            return;
        },
        .list => return cli.list(out, arena, config, config_path) catch |err| {
            if (err == error.InvalidConfig) std.log.err("{s}: every line is KEY=value, a # comment, or a [name] for a connection (letters, digits, - _ .)", .{config_path.?}) else std.log.err("{any}", .{err});
            std.process.exit(1);
        },
        // Each says what went wrong, so only the exit status is left to give.
        .add => |a| return add(io, init.gpa, arena, out, config, config_path, a) catch std.process.exit(1),
        .remove => |name| return remove(io, arena, out, config, config_path, name) catch std.process.exit(1),
        .start => |s| s.target,
        .doctor => |t| t,
    };
    const chosen: ?[]const u8 = if (target) |t| if (cli.isUrl(t)) null else t else null;
    if (target != null and chosen == null) try env.put("DATABASE_URL", target.?);
    // Development keeps secrets in a git-ignored `.env`; the real
    // environment wins over it.
    if (std.Io.Dir.cwd().readFileAlloc(io, ".env", arena, .limited(64 * 1024))) |dotenv| {
        Settings.loadDotEnv(env, dotenv) catch |err| {
            std.log.err(".env: {any} (every line is KEY=value, or a # comment)", .{err});
            return err;
        };
    } else |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    }
    // Before any connection's settings go in, for switching to another.
    const base_env = try env.clone(arena);
    var connection_name: ?[]const u8 = null;
    if (config) |c| {
        connection_name = c.apply(env, arena, chosen) catch |err| {
            switch (err) {
                error.InvalidConfig => std.log.err("{s}: every line is KEY=value, a # comment, or a [name] for a connection (letters, digits, - _ .)", .{config_path.?}),
                error.UnknownConnection => std.log.err("no connection named {s} in {s}; there are: {s}", .{ chosen.?, config_path.?, joinedNames(arena, c) }),
                error.WhichConnection => std.log.err("which connection? run {s} with one of: {s}", .{ program, joinedNames(arena, c) }),
                else => {},
            }
            return err;
        };
        if (connection_name) |name| std.log.info("connection {s}, from {s}", .{ name, config_path.? });
    } else if (chosen) |name| {
        std.log.err("no connection named {s} yet; keep one with: {s} add {s} postgres://...", .{ name, program, name });
        return error.UnknownConnection;
    }
    var settings = Settings.fromEnv(env) catch |err| {
        std.log.err("bad environment: {any}", .{err});
        return err;
    };
    settings.connection_name = connection_name;
    if (env.get("HISTORY_DIR") == null) settings.history_dir = stateDir(arena, env) catch null;
    settings.check() catch |err| {
        std.log.err("refusing to start: {s}", .{switch (err) {
            error.DatabaseUrlMissing => "which database? ryven postgres://..., or keep one by name: ryven add NAME postgres://... (ryven -h for more)",
            error.AllowedEmailsMissing => "set ALLOWED_EMAILS, or any Google account could sign in",
            error.SignInRequiredOffLoopback => "HOST is not loopback, so sign-in must be on (GOOGLE_CLIENT_ID, GOOGLE_CLIENT_SECRET, SESSION_SECRET), or ALLOW_ANY_HOST_WITHOUT_SIGN_IN=1 where only this machine can reach the port",
        }});
        return err;
    };

    const uri = std.Uri.parse(settings.database_url.?) catch return error.InvalidDatabaseUrl;
    const doctor = command == .doctor;
    const db = pg.Pool.initUri(io, init.gpa, uri, .{ .size = if (doctor) 1 else settings.pool_size }) catch |err| {
        // Not the URL: it carries the password.
        std.log.err("could not open the database: {any}{s}", .{ err, cli.openHint(err) });
        return err;
    };
    defer db.deinit();
    if (doctor) {
        const fixes = try cli.doctor(out, arena, db, settings);
        out.flush() catch {};
        if (fixes > 0) std.process.exit(1);
        return;
    }

    var server: app.Server = undefined;
    try server.new(.{ .host = settings.host, .port = settings.port }, arena);
    defer server.deinit();
    // Leak-checked in Debug, and threadsafe as replies need.
    server.reply_allocator = init.gpa;

    try server.installSignalHandlers();
    try app.register(&server, settings, io, init.gpa, db, if (config_path) |path| .{ .config_path = path, .base_env = &base_env } else null);
    // Before `server.deinit`: queries still queued send their replies.
    defer app.deinit();

    // In a container (HOST=0.0.0.0) the address is wherever its port is
    // published, which only the host knows.
    if (app.serves_site and Settings.isLoopback(settings.host)) {
        std.log.info("ryven is at http://localhost:{d}", .{settings.port});
    }
    std.log.info("listening on {s}:{d}, CORS origin {s}, sign-in {s}", .{
        settings.host,
        settings.port,
        settings.allowed_origin,
        if (settings.signInConfigured()) "on" else if (settings.allow_any_host_without_sign_in) "off (ALLOW_ANY_HOST_WITHOUT_SIGN_IN)" else "off (loopback only)",
    });
    // On a thread with room for reverb's receive buffers; see `app.Config`.
    const loop = try std.Thread.spawn(.{ .stack_size = app.loop_stack_size }, listen, .{&server});
    if (env.get("STOP_WITH_STDIN") != null) {
        const watcher = try std.Thread.spawn(.{}, stopWithStdin, .{ io, &server });
        watcher.detach();
    }
    if (command.start.open) {
        if (app.serves_site) {
            cli.openBrowser(io, try std.fmt.allocPrint(arena, "http://localhost:{d}", .{settings.port}));
        } else std.log.warn("--open: this build serves the API alone; open the frontend's own address", .{});
    }
    loop.join();
    if (listen_error) |err| return err;
}

/// The config file: `RYVEN_CONFIG`, else `$XDG_CONFIG_HOME/ryven/config`,
/// else `~/.config/ryven/config`.
fn configPath(arena: std.mem.Allocator, env: *std.process.Environ.Map) !?[]const u8 {
    if (env.get("RYVEN_CONFIG")) |path| return path;
    if (env.get("XDG_CONFIG_HOME")) |dir| if (dir.len > 0) return try std.fs.path.join(arena, &.{ dir, "ryven", "config" });
    const home = env.get("HOME") orelse return null;
    return try std.fs.path.join(arena, &.{ home, ".config", "ryven", "config" });
}

/// Where ryven keeps what it writes for itself: `$XDG_STATE_HOME/ryven`,
/// else `~/.local/state/ryven`.
fn stateDir(arena: std.mem.Allocator, env: *std.process.Environ.Map) !?[]const u8 {
    if (env.get("XDG_STATE_HOME")) |dir| if (dir.len > 0) return try std.fs.path.join(arena, &.{ dir, "ryven" });
    const home = env.get("HOME") orelse return null;
    return try std.fs.path.join(arena, &.{ home, ".local", "state", "ryven" });
}

/// The config file, or null when there is none; one `RYVEN_CONFIG` names
/// must be there with `named_must_exist`. It holds passwords, so one others can read is warned of.
fn readConfig(io: std.Io, arena: std.mem.Allocator, env: *std.process.Environ.Map, path: ?[]const u8, named_must_exist: bool) !?Settings.Config {
    const p = path orelse return null;
    const contents = std.Io.Dir.cwd().readFileAlloc(io, p, arena, .limited(256 * 1024)) catch |err| switch (err) {
        error.FileNotFound => {
            if (named_must_exist and env.get("RYVEN_CONFIG") != null) {
                std.log.err("RYVEN_CONFIG names {s}, which is not there", .{p});
                return err;
            }
            return null;
        },
        else => {
            std.log.err("{s}: {any}", .{ p, err });
            return err;
        },
    };
    if (std.Io.Dir.cwd().statFile(io, p, .{})) |stat| {
        const Permissions = @TypeOf(stat.permissions);
        if (@hasDecl(Permissions, "toMode") and stat.permissions.toMode() & 0o077 != 0) {
            std.log.warn("{s} holds passwords and others on this machine can read it: chmod 600 {s}", .{ p, p });
        }
    } else |_| {}
    return .{ .contents = contents };
}

/// "local, staging", or "none yet".
fn joinedNames(arena: std.mem.Allocator, config: Settings.Config) []const u8 {
    const names = config.names(arena) catch return "?";
    if (names.len == 0) return "none yet";
    return std.mem.join(arena, ", ", names) catch "?";
}

/// `ryven add`: keeps a connection in the config file, once it connects.
fn add(io: std.Io, gpa: std.mem.Allocator, arena: std.mem.Allocator, out: *std.Io.Writer, config: ?Settings.Config, config_path: ?[]const u8, a: @FieldType(cli.Command, "add")) !void {
    const path = config_path orelse {
        std.log.err("no home to keep a config file in: set RYVEN_CONFIG to its path", .{});
        return error.NoConfigPath;
    };
    for (cli.reserved) |word| if (std.mem.eql(u8, word, a.name)) {
        std.log.err("{s} is one of ryven's commands; name it something else", .{a.name});
        return error.InvalidName;
    };
    if (!std.mem.startsWith(u8, a.url, "postgres://") and !std.mem.startsWith(u8, a.url, "postgresql://")) {
        std.log.err("a database's URL starts postgres:// (or postgresql://)", .{});
        return error.InvalidDatabaseUrl;
    }
    const contents = (config orelse Settings.Config{ .contents = "" }).added(arena, a.name, a.url, a.read_only) catch |err| {
        switch (err) {
            error.InvalidName => std.log.err("a name is letters, digits, - _ and . alone", .{}),
            error.ConnectionExists => std.log.err("{s} already has a {s}; ryven remove {s} first to replace it", .{ path, a.name, a.name }),
            error.InvalidDatabaseUrl => std.log.err("that URL cannot go on one line of the file", .{}),
            error.InvalidConfig => std.log.err("{s}: every line is KEY=value, a # comment, or a [name] for a connection; fix it first", .{path}),
            else => {},
        }
        return err;
    };
    if (a.check) {
        const uri = std.Uri.parse(a.url) catch {
            std.log.err("that is not a URL ryven can read", .{});
            return error.InvalidDatabaseUrl;
        };
        const db = pg.Pool.initUri(io, gpa, uri, .{ .size = 1 }) catch |err| {
            std.log.err("could not connect, so {s} is not kept: {any}{s} (--no-check keeps it anyway)", .{ a.name, err, cli.openHint(err) });
            return err;
        };
        db.deinit();
    }
    cli.writeConfig(io, path, contents) catch |err| {
        std.log.err("could not write {s}: {any}", .{ path, err });
        return err;
    };
    try out.print("Kept {s} in {s}{s}.\nStart it with: ryven {s}\n", .{ a.name, path, if (a.check) ", having connected" else "", a.name });
}

/// `ryven remove`: forgets a connection kept in the config file.
fn remove(io: std.Io, arena: std.mem.Allocator, out: *std.Io.Writer, config: ?Settings.Config, config_path: ?[]const u8, name: []const u8) !void {
    const c = config orelse {
        std.log.err("no databases are kept yet, so there is no {s} to remove", .{name});
        return error.UnknownConnection;
    };
    const contents = c.removed(arena, name) catch |err| {
        switch (err) {
            error.UnknownConnection => std.log.err("no connection named {s} in {s}; there are: {s}", .{ name, config_path.?, joinedNames(arena, c) }),
            error.InvalidConfig => std.log.err("{s}: every line is KEY=value, a # comment, or a [name] for a connection; fix it first", .{config_path.?}),
            else => {},
        }
        return err;
    };
    cli.writeConfig(io, config_path.?, contents) catch |err| {
        std.log.err("could not write {s}: {any}", .{ config_path.?, err });
        return err;
    };
    try out.print("Removed {s} from {s}.\n", .{ name, config_path.? });
}

var listen_error: ?anyerror = null;

fn listen(server: *app.Server) void {
    server.listen() catch |err| {
        listen_error = err;
    };
}

/// Ryven.app starts its server with a pipe for stdin and holds the other end,
/// which closes however the app ends.
fn stopWithStdin(io: std.Io, server: *app.Server) void {
    var buffer: [64]u8 = undefined;
    while (true) {
        const got = std.posix.read(std.posix.STDIN_FILENO, &buffer) catch break;
        if (got == 0) break;
    }
    server.stop();
    // A query can go on for as long as its timeout; nobody waits for it now.
    io.sleep(.fromSeconds(3), .awake) catch {};
    std.process.exit(0);
}

test {
    _ = Settings;
    _ = cli;
    _ = @import("query.zig");
    _ = @import("history.zig");
    _ = @import("tests.zig");
}
