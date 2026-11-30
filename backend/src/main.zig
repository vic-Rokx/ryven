const std = @import("std");
const app = @import("app.zig");
const Settings = @import("Settings.zig");
const pg = @import("pg_orm").pg;

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const arena = init.arena.allocator();
    const env = init.environ_map;
    // `ryven postgres://...`: the database to show, as DATABASE_URL would;
    // `ryven staging`: the config file's connection of that name.
    const args = try init.minimal.args.toSlice(arena);
    const config_path = configPath(arena, env) catch null;
    const config: ?Settings.Config = try readConfig(io, arena, env, config_path);
    if (args.len > 2 or (args.len == 2 and std.mem.startsWith(u8, args[1], "-"))) {
        usage(arena, args[0], config, config_path);
        std.process.exit(2);
    }
    const arg: ?[]const u8 = if (args.len == 2) args[1] else null;
    const chosen: ?[]const u8 = if (arg) |a| if (std.mem.indexOf(u8, a, "://") != null) null else a else null;
    if (arg != null and chosen == null) try env.put("DATABASE_URL", arg.?);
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
    var connection_name: ?[]const u8 = null;
    if (config) |c| {
        connection_name = c.apply(env, arena, chosen) catch |err| {
            switch (err) {
                error.InvalidConfig => std.log.err("{s}: every line is KEY=value, a # comment, or a [name] for a connection (letters, digits, - _ .)", .{config_path.?}),
                error.UnknownConnection => std.log.err("no connection named {s} in {s}; there are: {s}", .{ chosen.?, config_path.?, joinedNames(arena, c) }),
                error.WhichConnection => std.log.err("which connection? run {s} with one of: {s}", .{ std.fs.path.basename(args[0]), joinedNames(arena, c) }),
                else => {},
            }
            return err;
        };
        if (connection_name) |name| std.log.info("connection {s}, from {s}", .{ name, config_path.? });
    } else if (chosen) |name| {
        std.log.err("no config file to find {s} in: write {s}, with a [{s}] section and its DATABASE_URL", .{ name, config_path orelse "~/.config/ryven/config", name });
        return error.UnknownConnection;
    }
    var settings = Settings.fromEnv(env) catch |err| {
        std.log.err("bad environment: {any}", .{err});
        return err;
    };
    settings.connection_name = connection_name;
    settings.check() catch |err| {
        std.log.err("refusing to start: {s}", .{switch (err) {
            error.DatabaseUrlMissing => "set DATABASE_URL to the Postgres to show",
            error.AllowedEmailsMissing => "set ALLOWED_EMAILS, or any Google account could sign in",
            error.SignInRequiredOffLoopback => "HOST is not loopback, so sign-in must be on (GOOGLE_CLIENT_ID, GOOGLE_CLIENT_SECRET, SESSION_SECRET), or ALLOW_ANY_HOST_WITHOUT_SIGN_IN=1 where only this machine can reach the port",
        }});
        return err;
    };

    const uri = std.Uri.parse(settings.database_url.?) catch return error.InvalidDatabaseUrl;
    const db = pg.Pool.initUri(io, init.gpa, uri, .{ .size = settings.pool_size }) catch |err| {
        // Not the URL: it carries the password.
        std.log.err("could not open the database: {any}{s}", .{ err, switch (err) {
            error.UnsupportedSSLModeValue => "; sslmode may be disable, require or verify-full",
            error.SSLNotSupportedByServer => "; this Postgres does not take TLS, so drop sslmode",
            error.TlsCertificateNotVerified => "; no root this machine trusts signed the server's certificate: name the CA's file with sslrootcert=/path/to/ca.pem, or use sslmode=require",
            error.CertificateHostMismatch => "; the server's certificate is for another name (verify-full checks the host's name, and cannot check an IP address)",
            error.SSLVerifyPaths => "; the sslrootcert file could not be read",
            else => "",
        } });
        return err;
    };
    defer db.deinit();

    var server: app.Server = undefined;
    try server.new(.{ .host = settings.host, .port = settings.port }, arena);
    defer server.deinit();
    // Leak-checked in Debug, and threadsafe as replies need.
    server.reply_allocator = init.gpa;

    try server.installSignalHandlers();
    try app.register(&server, settings, io, init.gpa, db);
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

/// The config file, or null when there is none; one `RYVEN_CONFIG` names
/// must be there. It holds passwords, so one others can read is warned of.
fn readConfig(io: std.Io, arena: std.mem.Allocator, env: *std.process.Environ.Map, path: ?[]const u8) !?Settings.Config {
    const p = path orelse return null;
    const contents = std.Io.Dir.cwd().readFileAlloc(io, p, arena, .limited(256 * 1024)) catch |err| switch (err) {
        error.FileNotFound => {
            if (env.get("RYVEN_CONFIG") != null) {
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

fn usage(arena: std.mem.Allocator, program: []const u8, config: ?Settings.Config, path: ?[]const u8) void {
    const name = std.fs.path.basename(program);
    std.log.err(
        \\usage: {s} [NAME | DATABASE_URL]
        \\  NAME is a connection in {s}: a [NAME] section with its DATABASE_URL{s}{s}
        \\  every setting, there, in .env or in the environment: https://github.com/vic-Rokx/ryven/blob/main/backend/.env.example
    , .{
        name,
        path orelse "~/.config/ryven/config",
        if (config != null) "; there are: " else "",
        if (config) |c| joinedNames(arena, c) else "",
    });
}

var listen_error: ?anyerror = null;

fn listen(server: *app.Server) void {
    server.listen() catch |err| {
        listen_error = err;
    };
}

test {
    _ = Settings;
    _ = @import("query.zig");
    _ = @import("history.zig");
    _ = @import("tests.zig");
}
