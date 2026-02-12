const std = @import("std");
const Vapor = @import("vapor");
const JsonEditor = @import("JsonEditor.zig");

// ── Types ────────────────────────────────────────────────────────────

pub const Method = enum {
    GET,
    POST,
    PUT,
    DELETE,

    pub fn label(self: Method) []const u8 {
        return @tagName(self);
    }
};

pub const Header = struct {
    key: []const u8 = "",
    value: []const u8 = "",
    enabled: bool = true,
};

pub const Request = struct {
    id: []const u8 = "",
    title: []const u8 = "",
    method: Method = .GET,
    url: []const u8 = "",
    headers: []Header = &.{},
    body: []const u8 = "",
    opened: bool = false,
};

const JsonRequests = struct {
    requests: []const SerializedRequest = &.{},
};

const SerializedHeader = struct {
    key: []const u8 = "",
    value: []const u8 = "",
    enabled: bool = true,
};

const SerializedRequest = struct {
    id: []const u8 = "",
    title: []const u8 = "",
    method: []const u8 = "GET",
    url: []const u8 = "",
    headers: []const SerializedHeader = &.{},
    body: []const u8 = "",
    opened: bool = false,
};

// ── State ────────────────────────────────────────────────────────────

var requests: std.array_list.Managed(Request) = undefined;
var current_index: usize = 0;
var buffer: [16384]u8 = undefined;
var allocator: std.mem.Allocator = undefined;

// Editor references — each request gets its own body editor
pub var body_editors: Vapor.Array(*JsonEditor) = undefined;

pub fn items() []Request {
    return requests.items;
}

pub fn count() usize {
    return requests.items.len;
}

pub fn currentIndex() usize {
    return current_index;
}

pub fn currentRequest() Request {
    return requests.items[current_index];
}

pub fn currentRequestPtr() *Request {
    return &requests.items[current_index];
}

pub fn currentBodyEditor() *JsonEditor {
    return body_editors.items[current_index];
}

/// Returns the index of current_index within only the opened tabs.
pub fn currentOpenedIndex() ?usize {
    var opened_i: usize = 0;
    for (requests.items, 0..) |r, i| {
        if (!r.opened) continue;
        if (i == current_index) return opened_i;
        opened_i += 1;
    }
    return null;
}

/// Maps an index in the opened-tabs list back to the full requests index.
pub fn openedIndexToFull(opened_index: usize) ?usize {
    var opened_i: usize = 0;
    for (requests.items, 0..) |r, i| {
        if (!r.opened) continue;
        if (opened_i == opened_index) return i;
        opened_i += 1;
    }
    return null;
}

// ── Lifecycle ────────────────────────────────────────────────────────

const STORAGE_KEY = "ryven.requests";
const INDEX_KEY = "ryven.request_index";

pub fn init(alloc: std.mem.Allocator) void {
    allocator = alloc;
    requests = std.array_list.Managed(Request).init(Vapor.arena(.persist));
    body_editors = Vapor.array(*JsonEditor, .persist);
    loadFromStorage();
}

fn loadFromStorage() void {
    const json = Vapor.lib.getStore([]const u8, STORAGE_KEY) orelse "";
    current_index = Vapor.lib.getStore(usize, INDEX_KEY) orelse 0;

    const parsed: ?std.json.Parsed(JsonRequests) = std.json.parseFromSlice(
        JsonRequests,
        allocator,
        json,
        .{},
    ) catch |err| blk: {
        std.log.err("Failed to parse requests: {any}", .{err});
        break :blk null;
    };

    if (parsed) |p| {
        defer p.deinit();
        for (p.value.requests) |sr| {
            var header_list = Vapor.Array(Header).init(allocator);
            for (sr.headers) |sh| {
                header_list.append(.{
                    .key = allocator.dupe(u8, sh.key) catch unreachable,
                    .value = allocator.dupe(u8, sh.value) catch unreachable,
                    .enabled = sh.enabled,
                }) catch unreachable;
            }
            requests.append(.{
                .id = allocator.dupe(u8, sr.id) catch unreachable,
                .title = allocator.dupe(u8, sr.title) catch unreachable,
                .method = parseMethod(sr.method),
                .url = allocator.dupe(u8, sr.url) catch unreachable,
                .headers = header_list.items,
                .body = allocator.dupe(u8, sr.body) catch unreachable,
                .opened = sr.opened,
            }) catch unreachable;
            std.log.info("Request {s} {s} {s}", .{ sr.id, sr.title, sr.url });

            // Create editor for this request
            const editor = allocator.create(JsonEditor) catch unreachable;
            editor.* = JsonEditor.init();
            editor.text = requests.items[requests.items.len - 1].body;
            editor.parse();
            body_editors.append(editor) catch unreachable;
        }

        if (current_index >= requests.items.len) {
            current_index = if (requests.items.len > 0) requests.items.len - 1 else 0;
        }
        current_url = requests.items[current_index].url;
    }

    // If no requests loaded, create a default
    if (requests.items.len == 0) {
        _ = addRequest();
    }
}

fn parseMethod(s: []const u8) Method {
    if (std.mem.eql(u8, s, "POST")) return .POST;
    if (std.mem.eql(u8, s, "PUT")) return .PUT;
    if (std.mem.eql(u8, s, "DELETE")) return .DELETE;
    return .GET;
}

// ── Mutations ────────────────────────────────────────────────────────

fn setCurrentIndex(index: usize) void {
    current_index = index;
    Vapor.lib.store(INDEX_KEY, current_index);
}

var current_url: []const u8 = "";

pub fn currentUrlPtr() *[]const u8 {
    return &current_url;
}

pub fn selectAndLoad(index: usize) void {
    setCurrentIndex(index);
    current_url = requests.items[index].url;
}

pub fn addRequest() []const u8 {
    const title = Vapor.fmtArena("Request #{d}", .{requests.items.len + 1}, .persist);
    requests.append(.{
        .id = Vapor.fmtArena("{d}", .{std.time.milliTimestamp()}, .persist),
        .title = title,
        .method = .GET,
        .url = allocator.dupe(u8, "") catch unreachable,
        .headers = &.{},
        .body = allocator.dupe(u8, "") catch unreachable,
        .opened = true,
    }) catch unreachable;

    const editor = Vapor.arena(.persist).create(JsonEditor) catch unreachable;
    editor.* = JsonEditor.init();
    body_editors.append(editor) catch unreachable;

    selectAndLoad(requests.items.len - 1);
    persist();
    return title;
}

pub fn duplicateRequest(index: usize) void {
    const src = requests.items[index];
    var header_list = Vapor.Array(Header).init(allocator);
    for (src.headers) |h| {
        header_list.append(.{
            .key = allocator.dupe(u8, h.key) catch unreachable,
            .value = allocator.dupe(u8, h.value) catch unreachable,
            .enabled = h.enabled,
        }) catch unreachable;
    }
    requests.append(.{
        .id = Vapor.fmtArena("{d}", .{std.time.milliTimestamp()}, .persist),
        .title = Vapor.fmtArena("{s} (copy)", .{src.title}, .persist),
        .method = src.method,
        .url = allocator.dupe(u8, src.url) catch unreachable,
        .headers = header_list.items,
        .body = allocator.dupe(u8, src.body) catch unreachable,
        .opened = true,
    }) catch unreachable;

    const editor = allocator.create(JsonEditor) catch unreachable;
    editor.* = JsonEditor.init();
    editor.text = requests.items[requests.items.len - 1].body;
    body_editors.append(editor) catch unreachable;

    selectAndLoad(requests.items.len - 1);
    persist();
}

pub fn updateTitle(target: []const u8, new_title: []const u8) void {
    for (requests.items, 0..) |item, i| {
        if (std.mem.eql(u8, item.title, target)) {
            allocator.free(item.title);
            requests.items[i].title = Vapor.dupe(new_title, .persist);
            persist();
            break;
        }
    }
}

pub fn updateMethod(index: usize, method: Method) void {
    requests.items[index].method = method;
    persist();
}

pub fn updateUrl(index: usize, url: []const u8) void {
    requests.items[index].url = Vapor.dupe(url, .persist);
    current_url = requests.items[index].url;
    persist();
}

pub fn updateBody(index: usize, body: []const u8) void {
    allocator.free(requests.items[index].body);
    requests.items[index].body = Vapor.dupe(body, .persist);
    persist();
}

pub fn addHeader(index: usize) void {
    var header_list = Vapor.Array(Header).init(allocator);
    for (requests.items[index].headers) |h| {
        header_list.append(h) catch unreachable;
    }
    header_list.append(.{
        .key = allocator.dupe(u8, "") catch unreachable,
        .value = allocator.dupe(u8, "") catch unreachable,
        .enabled = true,
    }) catch unreachable;
    requests.items[index].headers = header_list.items;
    persist();
}

pub fn removeHeader(index: usize, header_idx: usize) void {
    var header_list = Vapor.Array(Header).init(allocator);
    for (requests.items[index].headers, 0..) |h, hi| {
        if (hi == header_idx) {
            allocator.free(h.key);
            allocator.free(h.value);
            continue;
        }
        header_list.append(h) catch unreachable;
    }
    requests.items[index].headers = header_list.items;
    persist();
}

pub fn updateHeaderKey(index: usize, header_idx: usize, key: []const u8) void {
    allocator.free(requests.items[index].headers[header_idx].key);
    requests.items[index].headers[header_idx].key = Vapor.dupe(key, .persist);
    persist();
}

pub fn updateHeaderValue(index: usize, header_idx: usize, value: []const u8) void {
    allocator.free(requests.items[index].headers[header_idx].value);
    requests.items[index].headers[header_idx].value = Vapor.dupe(value, .persist);
    persist();
}

pub fn toggleHeader(index: usize, header_idx: usize) void {
    requests.items[index].headers[header_idx].enabled = !requests.items[index].headers[header_idx].enabled;
    persist();
}

pub fn removeByTitle(name: []const u8) void {
    for (requests.items, 0..) |item, i| {
        if (std.mem.eql(u8, item.title, name)) {
            // Free resources
            allocator.free(item.title);
            allocator.free(item.url);
            allocator.free(item.body);
            for (item.headers) |h| {
                allocator.free(h.key);
                allocator.free(h.value);
            }

            _ = requests.orderedRemove(i);
            _ = body_editors.orderedRemove(i);

            if (requests.items.len == 0) {
                _ = addRequest();
            } else if (current_index >= requests.items.len) {
                selectAndLoad(requests.items.len - 1);
            } else if (current_index == i) {
                const new_idx = if (i < requests.items.len) i else requests.items.len - 1;
                selectAndLoad(new_idx);
            } else if (current_index > i) {
                current_index -= 1;
            }
            break;
        }
    }
    persistAll();
}

pub fn closeByTitle(name: []const u8) void {
    for (requests.items, 0..) |*item, i| {
        if (std.mem.eql(u8, item.title, name)) {
            item.opened = false;

            if (current_index == i) {
                if (findNearestOpened(i)) |new_idx| {
                    selectAndLoad(new_idx);
                } else {
                    requests.items[0].opened = true;
                    selectAndLoad(0);
                }
            }

            persistAll();
            break;
        }
    }
}

fn findNearestOpened(from: usize) ?usize {
    if (from > 0) {
        var j: usize = from - 1;
        while (true) {
            if (requests.items[j].opened) return j;
            if (j == 0) break;
            j -= 1;
        }
    }
    var j: usize = from + 1;
    while (j < requests.items.len) : (j += 1) {
        if (requests.items[j].opened) return j;
    }
    return null;
}

pub fn selectByTitle(name: []const u8) void {
    for (requests.items, 0..) |*item, i| {
        if (std.mem.eql(u8, item.title, name)) {
            item.opened = true;
            selectAndLoad(i);
            persist();
            return;
        }
    }
}

pub fn selectByOpenedIndex(opened_index: usize) void {
    if (openedIndexToFull(opened_index)) |full_idx| {
        requests.items[full_idx].opened = true;
        selectAndLoad(full_idx);
        persist();
    }
}

// ── Derived Lists ────────────────────────────────────────────────────

pub fn openedTitles() [][]const u8 {
    var result = Vapor.Array([]const u8).init(Vapor.arena(.frame));
    for (requests.items) |r| {
        if (r.opened) {
            result.append(r.title) catch unreachable;
        }
    }
    return result.items;
}

pub fn allTitles() [][]const u8 {
    var result = Vapor.Array([]const u8).init(Vapor.arena(.frame));
    for (requests.items) |r| {
        result.append(r.title) catch unreachable;
    }
    return result.items;
}

// ── Persistence ──────────────────────────────────────────────────────

fn persist() void {
    const frame = Vapor.arena(.frame);
    var serialized = Vapor.Array(SerializedRequest).init(frame);

    for (requests.items) |r| {
        var ser_headers = Vapor.Array(SerializedHeader).init(frame);
        for (r.headers) |h| {
            ser_headers.append(.{
                .key = h.key,
                .value = h.value,
                .enabled = h.enabled,
            }) catch unreachable;
        }
        serialized.append(.{
            .id = r.id,
            .title = r.title,
            .method = r.method.label(),
            .url = r.url,
            .headers = ser_headers.items,
            .body = r.body,
            .opened = r.opened,
        }) catch unreachable;
    }

    var writer = std.Io.Writer.fixed(&buffer);
    defer writer.flush() catch unreachable;
    std.json.Stringify.value(JsonRequests{ .requests = serialized.items }, .{}, &writer) catch unreachable;
    Vapor.lib.store(STORAGE_KEY, writer.buffer[0..writer.end]);
}

fn persistAll() void {
    persist();
    Vapor.lib.store(INDEX_KEY, current_index);
}
