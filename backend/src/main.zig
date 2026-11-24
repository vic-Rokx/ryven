const std = @import("std");
const app = @import("app.zig");
const Settings = @import("Settings.zig");
const pg = @import("pg_orm").pg;

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const arena = init.arena.allocator();
    // `ryven postgres://...`: the database to show, as DATABASE_URL would.
    const args = try init.minimal.args.toSlice(arena);
    if (args.len > 2 or (args.len == 2 and std.mem.startsWith(u8, args[1], "-"))) {
        std.log.err("usage: {s} [DATABASE_URL]; every other setting is an environment variable, each in https://github.com/vic-Rokx/ryven/blob/main/backend/.env.example", .{std.fs.path.basename(args[0])});
        std.process.exit(2);
    }
    if (args.len == 2) try init.environ_map.put("DATABASE_URL", args[1]);
    // Development keeps secrets in a git-ignored `.env`; the real
    // environment wins over it.
    if (std.Io.Dir.cwd().readFileAlloc(io, ".env", arena, .limited(64 * 1024))) |dotenv| {
        Settings.loadDotEnv(init.environ_map, dotenv) catch |err| {
            std.log.err(".env: {any} (every line is KEY=value, or a # comment)", .{err});
            return err;
        };
    } else |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    }
    const settings = Settings.fromEnv(init.environ_map) catch |err| {
        std.log.err("bad environment: {any}", .{err});
        return err;
    };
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
