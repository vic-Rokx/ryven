//! Runtime settings, read once from the environment in `main`.
//!
//! Zig 0.16 has no `getenv`; the environment arrives through
//! `std.process.Init`, so this takes the map rather than reading globals.
const std = @import("std");
const Environ = std.process.Environ;
const Cookie = @import("reverb").Cookie;

const Settings = @This();

/// Loopback by default: the dashboard runs whatever SQL it is sent, so
/// exposing it is a deliberate choice (`HOST=0.0.0.0`), and one `check`
/// allows only with sign-in on, or with `allow_any_host_without_sign_in`.
host: []const u8 = "127.0.0.1",
/// Lets sign-in be off on a host that is not loopback. For a container,
/// which must listen on 0.0.0.0 to be reached at all, when its port is
/// published only on the machine's loopback (`127.0.0.1:8080:8080`).
allow_any_host_without_sign_in: bool = false,
port: u16 = 8080,
/// The frontend's origin. Requests carry credentials, so CORS cannot use
/// `*` and must name the origin exactly. 5173 is metal's dev server.
allowed_origin: []const u8 = "http://localhost:5173",
/// The Postgres the dashboard shows. Required.
database_url: ?[]const u8 = null,
/// Connections to it, and so the most queries that run at once.
pool_size: u16 = 4,
/// Queries that may wait for a free connection. Past this a query answers
/// 503.
query_queue: u16 = 32,
/// Postgres cancels any statement that runs longer than this.
statement_timeout_ms: u32 = 30_000,
/// Makes transactions read-only by default. This guards against mistakes,
/// but SQL can turn it off again; to enforce read-only, connect as a role
/// that may only `SELECT`.
read_only: bool = false,
/// Google sign-in is on when the client id, its secret and
/// `session_secret` are all set (`signInConfigured`). The client is the
/// one the frontend's KeyStone names.
google_client_id: ?[]const u8 = null,
google_client_secret: ?[]const u8 = null,
/// Where Google sends the browser back: the frontend's `/auth/callback`.
/// Must be listed for the client in Google Cloud, and match exactly.
oauth_redirect_uri: []const u8 = "http://localhost:5173/auth/callback",
/// Google's token endpoint. Tests point it at a fake.
google_token_url: []const u8 = "https://oauth2.googleapis.com/token",
/// Signs session tokens (HMAC-SHA256). At least 32 bytes, random;
/// changing it signs everyone out.
session_secret: ?[]const u8 = null,
/// Who may sign in: email addresses, separated by commas. Google vouches
/// for any account, so without this list everyone would get a SQL prompt
/// on the database; sign-in refuses to start without it.
allowed_emails: []const u8 = "",
/// Mark session cookies `Secure`. On wherever the backend is served over
/// HTTPS.
secure_cookies: bool = false,
/// The session cookies' `SameSite`. `lax` works while the frontend is on
/// the same site as this backend (`app.example.com` and
/// `api.example.com`); a frontend on another site needs `none`, which
/// requires `SECURE_COOKIES`.
cookie_same_site: Cookie.SameSite = .lax,

pub fn fromEnv(env: *const Environ.Map) !Settings {
    var settings: Settings = .{};
    if (env.get("HOST")) |host| settings.host = host;
    if (env.get("ALLOW_ANY_HOST_WITHOUT_SIGN_IN")) |flag| settings.allow_any_host_without_sign_in = std.mem.eql(u8, flag, "1") or std.mem.eql(u8, flag, "true");
    if (env.get("PORT")) |port| {
        settings.port = std.fmt.parseInt(u16, port, 10) catch return error.InvalidPort;
    }
    if (env.get("ALLOWED_ORIGIN")) |origin| settings.allowed_origin = origin;
    if (env.get("DATABASE_URL")) |url| settings.database_url = url;
    settings.pool_size = try count(env, "POOL_SIZE", settings.pool_size);
    settings.query_queue = try count(env, "QUERY_QUEUE", settings.query_queue);
    if (env.get("STATEMENT_TIMEOUT_MS")) |ms| {
        settings.statement_timeout_ms = std.fmt.parseInt(u32, ms, 10) catch return error.InvalidStatementTimeout;
    }
    if (env.get("READ_ONLY")) |flag| settings.read_only = std.mem.eql(u8, flag, "1") or std.mem.eql(u8, flag, "true");
    if (env.get("GOOGLE_CLIENT_ID")) |id| settings.google_client_id = id;
    if (env.get("GOOGLE_CLIENT_SECRET")) |secret| settings.google_client_secret = secret;
    if (env.get("OAUTH_REDIRECT_URI")) |uri| settings.oauth_redirect_uri = uri;
    if (env.get("GOOGLE_TOKEN_URL")) |url| settings.google_token_url = url;
    if (env.get("SESSION_SECRET")) |secret| {
        if (secret.len < min_session_secret_len) return error.SessionSecretTooShort;
        settings.session_secret = secret;
    }
    if (env.get("ALLOWED_EMAILS")) |emails| settings.allowed_emails = emails;
    if (env.get("SECURE_COOKIES")) |flag| settings.secure_cookies = std.mem.eql(u8, flag, "1") or std.mem.eql(u8, flag, "true");
    if (env.get("COOKIE_SAMESITE")) |value| {
        settings.cookie_same_site = std.meta.stringToEnum(Cookie.SameSite, value) orelse return error.InvalidCookieSameSite;
    }
    // Browsers drop a SameSite=None cookie that is not also Secure.
    if (settings.cookie_same_site == .none and !settings.secure_cookies) return error.SameSiteNoneNeedsSecureCookies;
    return settings;
}

/// Refuses the settings a dashboard that runs SQL must not start with.
pub fn check(settings: *const Settings) !void {
    if (settings.database_url == null) return error.DatabaseUrlMissing;
    if (settings.signInConfigured()) {
        // Otherwise any Google account could sign in.
        if (!settings.anyAllowedEmail()) return error.AllowedEmailsMissing;
    } else if (!isLoopback(settings.host) and !settings.allow_any_host_without_sign_in) {
        // Without sign-in, whoever reaches the port runs SQL.
        return error.SignInRequiredOffLoopback;
    }
}

/// Adds the `KEY=value` lines of a `.env` file to `env`, for development,
/// where secrets live in a git-ignored file rather than the shell. A
/// variable already in `env` wins, so a deployment's environment is never
/// overridden by a stray file. Blank lines and `#` comments are skipped,
/// `export ` is allowed, and a value may be wrapped in single or double
/// quotes; nothing is expanded or unescaped.
pub fn loadDotEnv(env: *Environ.Map, contents: []const u8) !void {
    var lines = std.mem.splitScalar(u8, contents, '\n');
    while (lines.next()) |raw| {
        var line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (std.mem.startsWith(u8, line, "export ")) line = std.mem.trimStart(u8, line["export ".len..], " \t");
        const eq = std.mem.indexOfScalar(u8, line, '=') orelse return error.InvalidDotEnv;
        const key = std.mem.trimEnd(u8, line[0..eq], " \t");
        var value = std.mem.trimStart(u8, line[eq + 1 ..], " \t");
        if (value.len >= 2 and (value[0] == '"' or value[0] == '\'') and value[value.len - 1] == value[0]) {
            value = value[1 .. value.len - 1];
        }
        if (key.len == 0) return error.InvalidDotEnv;
        if (env.get(key) == null) try env.put(key, value);
    }
}

/// Whether Google sign-in is enabled.
pub fn signInConfigured(settings: *const Settings) bool {
    return settings.google_client_id != null and
        settings.google_client_secret != null and
        settings.session_secret != null;
}

/// Whether `email` is on `ALLOWED_EMAILS`. Case is ignored, as mail
/// providers ignore it.
pub fn emailAllowed(settings: *const Settings, email: []const u8) bool {
    var emails = std.mem.splitScalar(u8, settings.allowed_emails, ',');
    while (emails.next()) |entry| {
        const allowed = std.mem.trim(u8, entry, " \t");
        if (allowed.len > 0 and std.ascii.eqlIgnoreCase(allowed, email)) return true;
    }
    return false;
}

fn anyAllowedEmail(settings: *const Settings) bool {
    return std.mem.trim(u8, settings.allowed_emails, " \t,").len > 0;
}

pub fn isLoopback(host: []const u8) bool {
    return std.mem.eql(u8, host, "localhost") or
        std.mem.eql(u8, host, "::1") or
        std.mem.startsWith(u8, host, "127.");
}

/// HS256 keys shorter than the hash are weak; 32 bytes is SHA-256's size.
pub const min_session_secret_len = 32;

/// A size from `name`, or `default` if it is unset. Zero is refused: no
/// connections, or no queue, would answer every query with 503.
fn count(env: *const Environ.Map, name: []const u8, default: u16) !u16 {
    const text = env.get(name) orelse return default;
    const n = std.fmt.parseInt(u16, text, 10) catch return error.InvalidPoolSize;
    if (n == 0) return error.InvalidPoolSize;
    return n;
}

test "defaults when the environment is empty" {
    var env = Environ.Map.init(std.testing.allocator);
    defer env.deinit();

    const settings = try fromEnv(&env);
    try std.testing.expectEqualStrings("127.0.0.1", settings.host);
    try std.testing.expectEqual(@as(u16, 8080), settings.port);
    try std.testing.expectEqualStrings("http://localhost:5173", settings.allowed_origin);
    try std.testing.expectEqual(@as(u32, 30_000), settings.statement_timeout_ms);
}

test "reads overrides from the environment" {
    var env = Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    try env.put("HOST", "0.0.0.0");
    try env.put("PORT", "9090");
    try env.put("ALLOWED_ORIGIN", "https://ryven.example");
    try env.put("DATABASE_URL", "postgres://u:p@db:5432/app");
    try env.put("STATEMENT_TIMEOUT_MS", "5000");
    try env.put("READ_ONLY", "1");

    const settings = try fromEnv(&env);
    try std.testing.expectEqualStrings("0.0.0.0", settings.host);
    try std.testing.expectEqual(@as(u16, 9090), settings.port);
    try std.testing.expectEqualStrings("https://ryven.example", settings.allowed_origin);
    try std.testing.expectEqualStrings("postgres://u:p@db:5432/app", settings.database_url.?);
    try std.testing.expectEqual(@as(u32, 5000), settings.statement_timeout_ms);
    try std.testing.expect(settings.read_only);
}

test "rejects a port that is not a u16" {
    var env = Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    try env.put("PORT", "70000");

    try std.testing.expectError(error.InvalidPort, fromEnv(&env));
}

test "sign-in needs the client, its secret and a long enough session secret" {
    var env = Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    try env.put("GOOGLE_CLIENT_ID", "id");
    try env.put("GOOGLE_CLIENT_SECRET", "secret");
    try std.testing.expect(!(try fromEnv(&env)).signInConfigured());

    try env.put("SESSION_SECRET", "too short");
    try std.testing.expectError(error.SessionSecretTooShort, fromEnv(&env));

    try env.put("SESSION_SECRET", "0123456789abcdef0123456789abcdef");
    try std.testing.expect((try fromEnv(&env)).signInConfigured());
}

test "check refuses no database, sign-in for anyone, and an open port without sign-in" {
    var settings: Settings = .{};
    try std.testing.expectError(error.DatabaseUrlMissing, settings.check());

    settings.database_url = "postgres://localhost/app";
    try settings.check();

    settings.host = "0.0.0.0";
    try std.testing.expectError(error.SignInRequiredOffLoopback, settings.check());
    settings.allow_any_host_without_sign_in = true;
    try settings.check();
    settings.allow_any_host_without_sign_in = false;

    settings.google_client_id = "id";
    settings.google_client_secret = "secret";
    settings.session_secret = "0123456789abcdef0123456789abcdef";
    try std.testing.expectError(error.AllowedEmailsMissing, settings.check());
    settings.allowed_emails = " , ";
    try std.testing.expectError(error.AllowedEmailsMissing, settings.check());

    settings.allowed_emails = "ada@example.com";
    try settings.check();
}

test "the allow-list matches whole addresses, ignoring case and spaces" {
    const settings: Settings = .{ .allowed_emails = "ada@example.com, Grace@Example.com" };
    try std.testing.expect(settings.emailAllowed("ada@example.com"));
    try std.testing.expect(settings.emailAllowed("grace@example.com"));
    try std.testing.expect(!settings.emailAllowed("ada@example.co"));
    try std.testing.expect(!settings.emailAllowed("eve@example.com"));
    try std.testing.expect(!settings.emailAllowed(""));
}

test ".env adds what the environment lacks, and never overrides it" {
    var env = Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    try env.put("PORT", "9000");
    try loadDotEnv(&env,
        \\# local secrets
        \\
        \\PORT=8080
        \\export GOOGLE_CLIENT_ID = 123-abc.apps.googleusercontent.com
        \\GOOGLE_CLIENT_SECRET="se=cret # not a comment"
        \\SESSION_SECRET='0123456789abcdef0123456789abcdef'
        \\
    );
    try std.testing.expectEqualStrings("9000", env.get("PORT").?);
    try std.testing.expectEqualStrings("123-abc.apps.googleusercontent.com", env.get("GOOGLE_CLIENT_ID").?);
    try std.testing.expectEqualStrings("se=cret # not a comment", env.get("GOOGLE_CLIENT_SECRET").?);
    try std.testing.expectEqualStrings("0123456789abcdef0123456789abcdef", env.get("SESSION_SECRET").?);

    try std.testing.expectError(error.InvalidDotEnv, loadDotEnv(&env, "NOT A SETTING"));
}

test "SameSite is lax unless set, and none needs secure cookies" {
    var env = Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    try std.testing.expectEqual(Cookie.SameSite.lax, (try fromEnv(&env)).cookie_same_site);

    try env.put("COOKIE_SAMESITE", "none");
    try std.testing.expectError(error.SameSiteNoneNeedsSecureCookies, fromEnv(&env));
    try env.put("SECURE_COOKIES", "1");
    try std.testing.expectEqual(Cookie.SameSite.none, (try fromEnv(&env)).cookie_same_site);
}

test "pool sizes are read and must be positive" {
    var env = Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    try env.put("POOL_SIZE", "8");
    try std.testing.expectEqual(@as(u16, 8), (try fromEnv(&env)).pool_size);

    try env.put("QUERY_QUEUE", "0");
    try std.testing.expectError(error.InvalidPoolSize, fromEnv(&env));
}
