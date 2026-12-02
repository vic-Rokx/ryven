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
/// The config file's connection it came from (`Config`), if any: the
/// dashboard's name for it until a browser gives it another. Set by `main`.
connection_name: ?[]const u8 = null,
/// Where each database's samples are kept between runs, for the
/// overview's charts (`history.zig`); null keeps them in memory alone.
/// `main` sets it to `$XDG_STATE_HOME/ryven` or `~/.local/state/ryven`
/// unless `HISTORY_DIR` names another, or is empty for none.
history_dir: ?[]const u8 = null,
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
    if (env.get("HISTORY_DIR")) |dir| settings.history_dir = if (dir.len > 0) dir else null;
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
        const pair = parseLine(raw) catch return error.InvalidDotEnv;
        if (pair) |p| if (env.get(p.key) == null) try env.put(p.key, p.value);
    }
}

const Pair = struct { key: []const u8, value: []const u8 };

/// A `KEY=value` line as `loadDotEnv` reads one; null for a blank line or a
/// comment.
fn parseLine(raw: []const u8) error{InvalidLine}!?Pair {
    var line = std.mem.trim(u8, raw, " \t\r");
    if (line.len == 0 or line[0] == '#') return null;
    if (std.mem.startsWith(u8, line, "export ")) line = std.mem.trimStart(u8, line["export ".len..], " \t");
    const eq = std.mem.indexOfScalar(u8, line, '=') orelse return error.InvalidLine;
    const key = std.mem.trimEnd(u8, line[0..eq], " \t");
    var value = std.mem.trimStart(u8, line[eq + 1 ..], " \t");
    if (value.len >= 2 and (value[0] == '"' or value[0] == '\'') and value[value.len - 1] == value[0]) {
        value = value[1 .. value.len - 1];
    }
    if (key.len == 0) return error.InvalidLine;
    return .{ .key = key, .value = value };
}

/// ryven's config file, `~/.config/ryven/config` (see `main`): the lines
/// of a `.env`, for every connection, then a `[name]` section for each
/// saved connection, with its own `DATABASE_URL` and any other setting.
///
///     PORT=8080
///
///     [local]
///     DATABASE_URL=postgres://postgres@127.0.0.1:5432/app
///
///     [staging]
///     DATABASE_URL=postgres://reader:secret@db.example.com/app
///     READ_ONLY=1
pub const Config = struct {
    contents: []const u8,

    /// One line's place in the file: the section it is in, if any, and its
    /// setting, or the start of a section.
    const Line = union(enum) { section: []const u8, setting: struct { in: ?[]const u8, pair: Pair } };

    const Lines = struct {
        lines: std.mem.SplitIterator(u8, .scalar),
        section: ?[]const u8 = null,

        fn next(it: *Lines) error{InvalidConfig}!?Line {
            while (it.lines.next()) |raw| {
                const line = std.mem.trim(u8, raw, " \t\r");
                if (line.len > 0 and line[0] == '[') {
                    if (line[line.len - 1] != ']') return error.InvalidConfig;
                    const name = std.mem.trim(u8, line[1 .. line.len - 1], " \t");
                    if (!validName(name)) return error.InvalidConfig;
                    it.section = name;
                    return .{ .section = name };
                }
                const pair = parseLine(line) catch return error.InvalidConfig;
                if (pair) |p| return .{ .setting = .{ .in = it.section, .pair = p } };
            }
            return null;
        }
    };

    fn lines(config: Config) Lines {
        return .{ .lines = std.mem.splitScalar(u8, config.contents, '\n') };
    }

    /// A connection's name: letters, digits, `-`, `_` and `.`, so it can be
    /// typed after `ryven` as it is.
    pub fn validName(name: []const u8) bool {
        if (name.len == 0) return false;
        for (name) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_' and c != '.') return false;
        return true;
    }

    /// The connections' names, in the file's order.
    pub fn names(config: Config, allocator: std.mem.Allocator) ![]const []const u8 {
        var list: std.ArrayList([]const u8) = .empty;
        var it = config.lines();
        while (try it.next()) |line| switch (line) {
            .section => |name| {
                for (list.items) |seen| {
                    if (std.mem.eql(u8, seen, name)) break;
                } else try list.append(allocator, name);
            },
            .setting => {},
        };
        return list.toOwnedSlice(allocator);
    }

    /// Puts in `env` what it lacks: the settings of the connection used,
    /// then those before any section. Which connection: `chosen` when given,
    /// whose `DATABASE_URL` then wins over the environment's, as it was
    /// named on the command line; else none, when `env` has a
    /// `DATABASE_URL` already; else the only one. Returns the one used.
    pub fn apply(config: Config, env: *Environ.Map, allocator: std.mem.Allocator, chosen: ?[]const u8) !?[]const u8 {
        const all = try config.names(allocator);
        const used: ?[]const u8 = if (chosen) |name| blk: {
            for (all) |n| if (std.mem.eql(u8, n, name)) break :blk n;
            return error.UnknownConnection;
        } else if (env.get("DATABASE_URL") != null or all.len == 0)
            null
        else if (all.len == 1)
            all[0]
        else
            return error.WhichConnection;
        // The connection's own settings first, so they win over the
        // file's shared ones, which come before every section.
        if (used) |name| try config.put(env, name, chosen != null);
        try config.put(env, null, false);
        return used;
    }

    /// The settings `ryven NAME` starts with: `base`'s, the environment
    /// and `.env` before any section was put in, with section `name`'s
    /// added as `apply` adds them. Allocated from `allocator`.
    pub fn settingsFor(config: Config, base: *const Environ.Map, allocator: std.mem.Allocator, name: []const u8) !Settings {
        var env = try base.clone(allocator);
        _ = try config.apply(&env, allocator, name);
        var settings = try fromEnv(&env);
        settings.connection_name = name;
        return settings;
    }

    /// Section `in`'s first `key`, or null.
    pub fn get(config: Config, in: []const u8, key: []const u8) !?[]const u8 {
        var it = config.lines();
        while (try it.next()) |line| switch (line) {
            .section => {},
            .setting => |s| if (s.in != null and std.mem.eql(u8, s.in.?, in) and std.mem.eql(u8, s.pair.key, key)) return s.pair.value,
        };
        return null;
    }

    /// The file with a `[name]` section for `url` at its end, and
    /// `READ_ONLY=1` in it with `read_only`. The file must read as one.
    pub fn added(config: Config, allocator: std.mem.Allocator, name: []const u8, url: []const u8, read_only: bool) ![]u8 {
        if (!validName(name)) return error.InvalidName;
        for (try config.names(allocator)) |n| if (std.mem.eql(u8, n, name)) return error.ConnectionExists;
        // A line of its own, without quotes the line would take off.
        if (url.len == 0 or std.mem.indexOfAny(u8, url, "\r\n") != null or url[0] == '"' or url[0] == '\'') return error.InvalidDatabaseUrl;
        var out: std.Io.Writer.Allocating = .init(allocator);
        const w = &out.writer;
        const before = std.mem.trimEnd(u8, config.contents, " \t\r\n");
        try w.writeAll(before);
        if (before.len > 0) try w.writeAll("\n\n");
        try w.print("[{s}]\nDATABASE_URL={s}\n", .{ name, url });
        if (read_only) try w.writeAll("READ_ONLY=1\n");
        return out.toOwnedSlice();
    }

    /// The file without section `name`: its `[name]` line through its last
    /// setting, and the blank lines after. Comments after its last setting
    /// stay, as they are more likely the next section's.
    pub fn removed(config: Config, allocator: std.mem.Allocator, name: []const u8) ![]u8 {
        for (try config.names(allocator)) |n| {
            if (std.mem.eql(u8, n, name)) break;
        } else return error.UnknownConnection;
        var all: std.ArrayList([]const u8) = .empty;
        var split = std.mem.splitScalar(u8, config.contents, '\n');
        while (split.next()) |raw| try all.append(allocator, raw);
        var kept: std.ArrayList([]const u8) = .empty;
        var i: usize = 0;
        while (i < all.items.len) {
            if (!isSection(all.items[i], name)) {
                try kept.append(allocator, all.items[i]);
                i += 1;
                continue;
            }
            var last = i;
            var j = i + 1;
            while (j < all.items.len and !isSection(all.items[j], null)) : (j += 1) {
                if ((parseLine(all.items[j]) catch null) != null) last = j;
            }
            i = last + 1;
            while (i < all.items.len and std.mem.trim(u8, all.items[i], " \t\r").len == 0) i += 1;
        }
        const body = std.mem.trimEnd(u8, try std.mem.join(allocator, "\n", kept.items), " \t\r\n");
        if (body.len == 0) return allocator.dupe(u8, "");
        return std.mem.concat(allocator, u8, &.{ body, "\n" });
    }

    /// Whether `raw` starts section `name`, or any section for null.
    fn isSection(raw: []const u8, name: ?[]const u8) bool {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len < 2 or line[0] != '[' or line[line.len - 1] != ']') return false;
        const n = name orelse return true;
        return std.mem.eql(u8, std.mem.trim(u8, line[1 .. line.len - 1], " \t"), n);
    }

    /// Puts in `env` what it lacks of section `in`'s settings, or of the
    /// shared ones before any section for null; with `named`, the section's
    /// `DATABASE_URL` even when `env` has one.
    fn put(config: Config, env: *Environ.Map, in: ?[]const u8, named: bool) !void {
        var it = config.lines();
        while (try it.next()) |line| switch (line) {
            .section => {},
            .setting => |s| {
                const here = if (in) |name| s.in != null and std.mem.eql(u8, s.in.?, name) else s.in == null;
                if (!here) continue;
                const force = named and std.mem.eql(u8, s.pair.key, "DATABASE_URL");
                if (force or env.get(s.pair.key) == null) try env.put(s.pair.key, s.pair.value);
            },
        };
    }
};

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

const sample_config =
    \\# Shared by every connection.
    \\PORT=8090
    \\READ_ONLY=0
    \\
    \\[local]
    \\DATABASE_URL=postgres://postgres@127.0.0.1:5432/app
    \\
    \\[staging]
    \\DATABASE_URL = "postgres://reader:se=cret@db.example.com/app"
    \\READ_ONLY=1
    \\
;

test "the config file's connections, in its order" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const names = try (Config{ .contents = sample_config }).names(arena.allocator());
    try std.testing.expectEqual(@as(usize, 2), names.len);
    try std.testing.expectEqualStrings("local", names[0]);
    try std.testing.expectEqualStrings("staging", names[1]);
}

test "a connection named on the command line wins; its settings over the shared ones" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var env = Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    // A .env's database, which the name on the command line overrides.
    try env.put("DATABASE_URL", "postgres://from-dotenv/app");
    const used = try (Config{ .contents = sample_config }).apply(&env, arena.allocator(), "staging");
    try std.testing.expectEqualStrings("staging", used.?);
    try std.testing.expectEqualStrings("postgres://reader:se=cret@db.example.com/app", env.get("DATABASE_URL").?);
    try std.testing.expectEqualStrings("1", env.get("READ_ONLY").?);
    try std.testing.expectEqualStrings("8090", env.get("PORT").?);
}

test "the environment wins over the config file, but for the database named" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var env = Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    try env.put("READ_ONLY", "0");
    try env.put("PORT", "9000");
    _ = try (Config{ .contents = sample_config }).apply(&env, arena.allocator(), "staging");
    try std.testing.expectEqualStrings("0", env.get("READ_ONLY").?);
    try std.testing.expectEqualStrings("9000", env.get("PORT").?);
}

test "with none named: the environment's database, else the only one, else which?" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const two: Config = .{ .contents = sample_config };
    {
        var env = Environ.Map.init(std.testing.allocator);
        defer env.deinit();
        try std.testing.expectError(error.WhichConnection, two.apply(&env, arena.allocator(), null));
        try std.testing.expectError(error.UnknownConnection, two.apply(&env, arena.allocator(), "prod"));
    }
    {
        var env = Environ.Map.init(std.testing.allocator);
        defer env.deinit();
        try env.put("DATABASE_URL", "postgres://from-env/app");
        try std.testing.expectEqual(@as(?[]const u8, null), try two.apply(&env, arena.allocator(), null));
        try std.testing.expectEqualStrings("postgres://from-env/app", env.get("DATABASE_URL").?);
        // The shared settings still apply.
        try std.testing.expectEqualStrings("8090", env.get("PORT").?);
    }
    {
        var env = Environ.Map.init(std.testing.allocator);
        defer env.deinit();
        const one: Config = .{ .contents = "[only]\nDATABASE_URL=postgres://one/app\n" };
        try std.testing.expectEqualStrings("only", (try one.apply(&env, arena.allocator(), null)).?);
        try std.testing.expectEqualStrings("postgres://one/app", env.get("DATABASE_URL").?);
    }
}

test "a config file that is not KEY=value lines and [name] sections is refused" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var env = Environ.Map.init(std.testing.allocator);
    defer env.deinit();
    for ([_][]const u8{ "NOT A SETTING", "[local\nDATABASE_URL=x", "[]\n", "[two words]\n" }) |contents| {
        try std.testing.expectError(error.InvalidConfig, (Config{ .contents = contents }).apply(&env, arena.allocator(), null));
    }
}

test "a connection added goes at the end, once, and reads back" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const config: Config = .{ .contents = sample_config };
    const contents = try config.added(a, "prod", "postgres://reader@db.example.com/app?sslmode=verify-full", true);
    try std.testing.expect(std.mem.endsWith(u8, contents, "READ_ONLY=1\n\n[prod]\nDATABASE_URL=postgres://reader@db.example.com/app?sslmode=verify-full\nREAD_ONLY=1\n"));
    const with: Config = .{ .contents = contents };
    try std.testing.expectEqual(@as(usize, 3), (try with.names(a)).len);
    try std.testing.expectEqualStrings("postgres://reader@db.example.com/app?sslmode=verify-full", (try with.get("prod", "DATABASE_URL")).?);
    try std.testing.expectEqualStrings("1", (try with.get("prod", "READ_ONLY")).?);
    try std.testing.expectEqual(@as(?[]const u8, null), try with.get("local", "READ_ONLY"));

    try std.testing.expectEqualStrings("[first]\nDATABASE_URL=postgres://one/app\n", try (Config{ .contents = "" }).added(a, "first", "postgres://one/app", false));
    try std.testing.expectError(error.ConnectionExists, config.added(a, "staging", "postgres://x/app", false));
    try std.testing.expectError(error.InvalidName, config.added(a, "two words", "postgres://x/app", false));
    try std.testing.expectError(error.InvalidDatabaseUrl, config.added(a, "x", "postgres://x/app\nHOST=0.0.0.0", false));
    try std.testing.expectError(error.InvalidConfig, (Config{ .contents = "NOT A SETTING" }).added(a, "x", "postgres://x/app", false));
}

test "a connection removed takes its settings, and leaves the rest as written" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const config: Config = .{ .contents = sample_config };
    try std.testing.expectEqualStrings(
        \\# Shared by every connection.
        \\PORT=8090
        \\READ_ONLY=0
        \\
        \\[staging]
        \\DATABASE_URL = "postgres://reader:se=cret@db.example.com/app"
        \\READ_ONLY=1
        \\
    , try config.removed(a, "local"));
    try std.testing.expectEqualStrings(
        \\# Shared by every connection.
        \\PORT=8090
        \\READ_ONLY=0
        \\
        \\[local]
        \\DATABASE_URL=postgres://postgres@127.0.0.1:5432/app
        \\
    , try config.removed(a, "staging"));
    // A comment after a section's settings is the next one's.
    try std.testing.expectEqualStrings("[a]\nDATABASE_URL=a\n\n# the next\n[c]\nDATABASE_URL=c\n", try (Config{ .contents = "[a]\nDATABASE_URL=a\n\n[b]\nDATABASE_URL=b\n\n# the next\n[c]\nDATABASE_URL=c\n" }).removed(a, "b"));
    try std.testing.expectEqualStrings("", try (Config{ .contents = "[only]\nDATABASE_URL=x\n" }).removed(a, "only"));
    try std.testing.expectError(error.UnknownConnection, config.removed(a, "prod"));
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
