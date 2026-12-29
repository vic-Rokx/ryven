//! Ryven.app's own server: `ryven-server` in the app, on a free port. It
//! starts with the app and stops with it, however the app ends, as the server
//! stops when the pipe that is its stdin closes (`STOP_WITH_STDIN`).
//!
//! Without that program next to it, as under `metal vapor run --mac`, or when a
//! ryven runs on this machine already, the app uses the one at
//! `backend_base_url`.
const std = @import("std");
const c = std.c;
const Vapor = @import("vapor");
const build_options = @import("build_options");
const Keychain = @import("Keychain.zig");

/// Where the API is.
pub var base_url: []const u8 = build_options.backend_base_url;

pub const Phase = enum { asking, starting, running };
/// Of the app's own server; null when it uses another one.
pub var phase: ?Phase = null;
/// Why the last start failed, or empty.
pub var problem: []const u8 = "";

pub const Database = union(enum) {
    /// The one whose URL is in the keychain.
    kept_url,
    /// A connection in ryven's config file, by name.
    named: []const u8,
    url: []const u8,
};

/// Which database to open the app on: "url", or "name:staging". Not the URL.
const choice_key = "ryven.database";
/// "1" once a URL is in the keychain.
const kept_key = "ryven.database.kept";
/// Why the server stopped by itself, for the app that starts over after it.
const problem_key = "ryven.database.problem";

var program: [:0]const u8 = "";
var log_path: [:0]const u8 = "";
var process: ?struct { pid: c.pid_t, port: u16, stdin: c.fd_t, database: Database } = null;

fn gpa() std.mem.Allocator {
    return Vapor.arena(.persist);
}

/// Before the pages are registered. Opens /connect unless a server is there.
pub fn init() void {
    program = helperPath() orelse return;
    if (isRyven(portOf(build_options.backend_base_url) orelse 8080)) return;
    phase = .asking;
    Vapor.navigate("/connect");
    if (Vapor.load([]const u8, problem_key)) |said| if (said.len > 0) {
        problem = Vapor.persist.dupe(said);
        Vapor.store(problem_key, "");
        return;
    };
    const choice = chosen() orelse return;
    phase = .starting;
    // Once the window is there: macOS may ask whether the app can read the
    // keychain.
    Vapor.timeout("ryven-server", 50, start, .{choice});
}

fn chosen() ?Database {
    const choice = Vapor.load([]const u8, choice_key) orelse return null;
    if (std.mem.eql(u8, choice, "url")) return .kept_url;
    const name = std.mem.cutPrefix(u8, choice, "name:") orelse return null;
    return .{ .named = Vapor.persist.dupe(name) };
}

pub fn hasKeptUrl() bool {
    return std.mem.eql(u8, Vapor.load([]const u8, kept_key) orelse return false, "1");
}

pub fn start(database: Database) void {
    stop();
    phase = .starting;
    problem = "";
    spawn(database) catch |err| {
        phase = .asking;
        problem = switch (err) {
            error.NoKeptUrl => "The kept database URL could not be read from the keychain.",
            else => Vapor.persist.fmt("The server could not be started ({t}).", .{err}),
        };
        return;
    };
    Vapor.timeout("ryven-server", 50, watch, .{});
}

/// Gives up a start that takes long, as one to a host that does not answer.
pub fn cancel() void {
    stop();
    phase = .asking;
}

/// Shows another of the databases `GET /connections` lists. The app starts
/// over, so nothing read from the old one is left.
pub fn use(name: ?[]const u8) void {
    keep(if (name) |n| .{ .named = n } else .kept_url);
    stop();
    Vapor.redirect("/");
}

/// Asks for a database again.
pub fn change() void {
    stop();
    Vapor.store(choice_key, "");
    Vapor.redirect("/");
}

fn stop() void {
    Vapor.lib.cancelTimeout("ryven-server");
    const old = process orelse return;
    process = null;
    _ = c.close(old.stdin);
    _ = c.kill(old.pid, .TERM);
    var status: c_int = 0;
    for (0..100) |_| {
        if (c.waitpid(old.pid, &status, c.W.NOHANG) != 0) return;
        _ = c.nanosleep(&.{ .sec = 0, .nsec = 10 * std.time.ns_per_ms }, null);
    }
    _ = c.kill(old.pid, .KILL);
    _ = c.waitpid(old.pid, &status, 0);
}

/// Until the server answers, and then whether it still runs.
fn watch() void {
    const now = process orelse return;
    var status: c_int = 0;
    if (c.waitpid(now.pid, &status, c.W.NOHANG) == now.pid) {
        process = null;
        _ = c.close(now.stdin);
        problem = lastError() orelse "The server stopped.";
        const was_running = phase == .running;
        phase = .asking;
        if (!was_running) return Vapor.cycle();
        Vapor.store(problem_key, problem);
        return Vapor.redirect("/");
    }
    if (phase == .starting and isRyven(now.port)) {
        phase = .running;
        base_url = Vapor.persist.fmt("http://localhost:{d}", .{now.port});
        keep(now.database);
        Vapor.navigate("/");
    }
    Vapor.timeout("ryven-server", if (phase == .running) 2000 else 50, watch, .{});
}

fn keep(database: Database) void {
    switch (database) {
        .kept_url => Vapor.store(choice_key, "url"),
        .url => |url| {
            Keychain.save(url) catch {
                std.log.warn("the database's URL could not be kept in the keychain; ryven asks for it again next time", .{});
                return;
            };
            Vapor.store(choice_key, "url");
            Vapor.store(kept_key, "1");
        },
        .named => |name| Vapor.store(choice_key, Vapor.frame.fmt("name:{s}", .{name})),
    }
}

/// The names in ryven's config file, which `ryven add` keeps databases in.
pub fn names(allocator: std.mem.Allocator) []const []const u8 {
    const contents = readFile(allocator, configPath(allocator) orelse return &.{}) orelse return &.{};
    var list: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeAny(u8, contents, "\r\n");
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t");
        if (line.len > 2 and line[0] == '[' and line[line.len - 1] == ']') list.append(allocator, line[1 .. line.len - 1]) catch break;
    }
    return list.items;
}

fn configPath(allocator: std.mem.Allocator) ?[:0]const u8 {
    if (environment("RYVEN_CONFIG")) |path| return allocator.dupeSentinel(u8, path, 0) catch null;
    if (environment("XDG_CONFIG_HOME")) |dir| if (dir.len > 0) return std.fmt.allocPrintSentinel(allocator, "{s}/ryven/config", .{dir}, 0) catch null;
    return std.fmt.allocPrintSentinel(allocator, "{s}/.config/ryven/config", .{environment("HOME") orelse return null}, 0) catch null;
}

fn environment(name: [*:0]const u8) ?[]const u8 {
    return std.mem.span(c.getenv(name) orelse return null);
}

// ── The process ─────────────────────────────────────────────────────────────

/// What the server gets of the app's environment.
const passed_on = [_][*:0]const u8{ "HOME", "PATH", "TMPDIR", "USER", "LANG", "RYVEN_CONFIG", "XDG_CONFIG_HOME", "XDG_STATE_HOME", "HISTORY_DIR" };

fn spawn(database: Database) !void {
    var arena_state: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const port = try freePort();
    var env: std.ArrayList(?[*:0]const u8) = .empty;
    for (passed_on) |name| if (c.getenv(name)) |value| {
        try env.append(arena, try std.fmt.allocPrintSentinel(arena, "{s}={s}", .{ name, value }, 0));
    };
    try env.append(arena, try std.fmt.allocPrintSentinel(arena, "PORT={d}", .{port}, 0));
    try env.append(arena, "HOST=127.0.0.1");
    try env.append(arena, "STOP_WITH_STDIN=1");
    try env.append(arena, "ALLOWED_ORIGIN=" ++ build_options.mac_origin);
    // Not an argument, which every user of the Mac could see.
    if (switch (database) {
        .kept_url => Keychain.load(arena) orelse return error.NoKeptUrl,
        .url => |url| url,
        .named => null,
    }) |url| try env.append(arena, try std.fmt.allocPrintSentinel(arena, "DATABASE_URL={s}", .{url}, 0));

    var argv: [3:null]?[*:0]const u8 = .{ program, null, null };
    if (database == .named) argv[1] = try arena.dupeSentinel(u8, database.named, 0);

    var pipe: [2]c.fd_t = undefined;
    if (c.pipe(&pipe) != 0) return error.NoPipe;
    defer _ = c.close(pipe[0]);
    errdefer _ = c.close(pipe[1]);
    // The app alone may hold this end: the server stops once it is closed.
    _ = c.fcntl(pipe[1], c.F.SETFD, @as(c_int, c.FD_CLOEXEC));

    log_path = try logPath();
    var actions: c.posix_spawn_file_actions_t = undefined;
    if (c.posix_spawn_file_actions_init(&actions) != 0) return error.OutOfMemory;
    defer _ = c.posix_spawn_file_actions_destroy(&actions);
    const write_only: c.O = .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true };
    // Not where the app was started from: the server reads a `.env` there.
    _ = c.posix_spawn_file_actions_addchdir_np(&actions, "/");
    _ = c.posix_spawn_file_actions_adddup2(&actions, pipe[0], 0);
    _ = c.posix_spawn_file_actions_addopen(&actions, 1, log_path, @bitCast(write_only), 0o600);
    _ = c.posix_spawn_file_actions_adddup2(&actions, 1, 2);

    var pid: c.pid_t = 0;
    if (c.posix_spawn(&pid, program, &actions, null, &argv, (try env.toOwnedSliceSentinel(arena, null)).ptr) != 0) return error.CannotStart;
    process = .{ .pid = pid, .port = port, .stdin = pipe[1], .database = database };
}

extern "c" fn _NSGetExecutablePath(buffer: [*]u8, size: *u32) c_int;

/// `Contents/Helpers/ryven-server` of the app this runs from.
fn helperPath() ?[:0]const u8 {
    var buffer: [4096]u8 = undefined;
    var size: u32 = buffer.len;
    if (_NSGetExecutablePath(&buffer, &size) != 0) return null;
    const contents = std.fs.path.dirname(std.fs.path.dirname(std.mem.sliceTo(&buffer, 0)) orelse return null) orelse return null;
    const path = std.fmt.allocPrintSentinel(gpa(), "{s}/Helpers/ryven-server", .{contents}, 0) catch return null;
    return if (c.access(path, c.X_OK) == 0) path else null;
}

/// ~/Library/Logs/Ryven/server.log, where Console.app looks.
fn logPath() ![:0]const u8 {
    if (log_path.len > 0) return log_path;
    const home = environment("HOME") orelse return error.NoHome;
    const folder = try std.fmt.allocPrintSentinel(gpa(), "{s}/Library/Logs/Ryven", .{home}, 0);
    _ = c.mkdir(folder, 0o700);
    return std.fmt.allocPrintSentinel(gpa(), "{s}/server.log", .{folder}, 0);
}

/// What the server said was wrong, last.
fn lastError() ?[]const u8 {
    const contents = readFile(gpa(), log_path) orelse return null;
    var found: ?[]const u8 = null;
    var lines = std.mem.tokenizeScalar(u8, contents, '\n');
    while (lines.next()) |line| {
        if (std.mem.cutPrefix(u8, line, "error: ")) |said| if (std.mem.indexOfScalar(u8, said, ' ') != null) {
            found = said;
        };
    }
    return found;
}

fn readFile(allocator: std.mem.Allocator, path: [:0]const u8) ?[]const u8 {
    const file = c.open(path, .{ .ACCMODE = .RDONLY });
    if (file < 0) return null;
    defer _ = c.close(file);
    const buffer = allocator.alloc(u8, 64 * 1024) catch return null;
    var len: usize = 0;
    while (len < buffer.len) {
        const got = c.read(file, buffer[len..].ptr, buffer.len - len);
        if (got <= 0) break;
        len += @intCast(got);
    }
    return buffer[0..len];
}

// ── Its port ────────────────────────────────────────────────────────────────

fn loopback(port: u16) c.sockaddr.in {
    return .{ .port = std.mem.nativeToBig(u16, port), .addr = std.mem.nativeToBig(u32, 0x7f000001) };
}

fn freePort() !u16 {
    const socket = c.socket(c.AF.INET, c.SOCK.STREAM, 0);
    if (socket < 0) return error.NoSocket;
    defer _ = c.close(socket);
    var address = loopback(0);
    var size: c.socklen_t = @sizeOf(c.sockaddr.in);
    if (c.bind(socket, @ptrCast(&address), size) != 0) return error.NoPort;
    if (c.getsockname(socket, @ptrCast(&address), &size) != 0) return error.NoPort;
    return std.mem.bigToNative(u16, address.port);
}

fn portOf(url: []const u8) ?u16 {
    return (std.Uri.parse(url) catch return null).port;
}

/// Whether a ryven answers on this machine's `port`. Another program there
/// gets half a second.
fn isRyven(port: u16) bool {
    const socket = c.socket(c.AF.INET, c.SOCK.STREAM, 0);
    if (socket < 0) return false;
    defer _ = c.close(socket);
    const wait: c.timeval = .{ .sec = 0, .usec = 500_000 };
    _ = c.setsockopt(socket, c.SOL.SOCKET, c.SO.RCVTIMEO, &wait, @sizeOf(c.timeval));
    const on: c_int = 1;
    _ = c.setsockopt(socket, c.SOL.SOCKET, c.SO.NOSIGPIPE, &on, @sizeOf(c_int));
    const address = loopback(port);
    if (c.connect(socket, @ptrCast(&address), @sizeOf(c.sockaddr.in)) != 0) return false;

    var buffer: [4096]u8 = undefined;
    const request = std.fmt.bufPrint(&buffer, "GET /connections HTTP/1.1\r\nHost: localhost:{d}\r\nOrigin: {s}\r\nConnection: close\r\n\r\n", .{ port, build_options.mac_origin }) catch return false;
    if (c.write(socket, request.ptr, request.len) != request.len) return false;
    var len: usize = 0;
    while (len < buffer.len) {
        const got = c.read(socket, buffer[len..].ptr, buffer.len - len);
        if (got <= 0) break;
        len += @intCast(got);
        if (std.mem.indexOf(u8, buffer[0..len], "{\"connections\":") != null) return true;
    }
    return false;
}
