// RequestStore.zig
const std = @import("std");
const Vapor = @import("vapor");
const JsonEditor = @import("../acorn/JsonEditor.zig");

// ── Types ────────────────────────────────────────────────────────────

pub const Method = enum {
    GET,
    POST,
    PUT,
    DELETE,
    PATCH,

    pub fn label(self: Method) []const u8 {
        return @tagName(self);
    }

    pub fn color(self: Method) Vapor.Types.Color {
        return switch (self) {
            .GET => .palette(.text_color),
            .POST => .palette(.tint),
            .PUT => .palette(.tint),
            .DELETE => .palette(.danger),
            .PATCH => .palette(.tint),
        };
    }
};

pub const Header = struct {
    key: []const u8 = "",
    value: []const u8 = "",
    enabled: bool = true,
};

/// Stable container for headers. Unlike a bare slice, this persists its
/// identity across add/remove operations — only the backing buffer may
/// reallocate, and the ArrayList struct itself lives at a fixed address
/// (persist-allocated). Fields can safely point into `.items[i]` as long
/// as `create()` refreshes pointers each frame (which it now does).
pub const HeaderList = struct {
    list: std.ArrayListUnmanaged(Header) = .empty,
    alloc: std.mem.Allocator,

    pub fn init(a: std.mem.Allocator) HeaderList {
        return .{ .alloc = a };
    }

    pub fn items(self: *HeaderList) []Header {
        return self.list.items;
    }

    pub fn len(self: *const HeaderList) usize {
        return self.list.items.len;
    }

    pub fn append(self: *HeaderList, header: Header) void {
        self.list.append(self.alloc, header) catch unreachable;
    }

    pub fn orderedRemove(self: *HeaderList, idx: usize) Header {
        return self.list.orderedRemove(idx);
    }
};

pub fn addHeaderWithValues(index: usize, key: []const u8, value: []const u8, enabled: bool) void {
    requests.items[index].header_list.append(.{
        .key = dupeStr(key),
        .value = dupeStr(value),
        .enabled = enabled,
    });
    persist();
}

pub const Request = struct {
    id: []const u8 = "",
    title: []const u8 = "",
    method: Method = .GET,
    url: []const u8 = "",
    header_list: *HeaderList,
    body: []const u8 = "",
    opened: bool = false,

    pub fn headers(self: *Request) []Header {
        return self.header_list.list.items;
    }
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

pub fn currentOpenedIndex() ?usize {
    var opened_i: usize = 0;
    for (requests.items, 0..) |r, i| {
        if (!r.opened) continue;
        if (i == current_index) return opened_i;
        opened_i += 1;
    }
    return null;
}

pub fn openedIndexToFull(opened_index: usize) ?usize {
    var opened_i: usize = 0;
    for (requests.items, 0..) |r, i| {
        if (!r.opened) continue;
        if (opened_i == opened_index) return i;
        opened_i += 1;
    }
    return null;
}

// ── Helpers ──────────────────────────────────────────────────────────

/// Duplicate a string into the persist allocator.
fn dupeStr(s: []const u8) []const u8 {
    return allocator.dupe(u8, s) catch |err| {
        std.log.err("Failed to duplicate string: {any}", .{err});
        unreachable;
    };
}

/// Free a string that was allocated with the persist allocator.
/// Handles empty string literals (which must not be freed) safely.
fn freeStr(s: []const u8) void {
    if (s.len == 0) return;
    allocator.free(s);
}

/// Create a new persist-allocated HeaderList.
fn createHeaderList() *HeaderList {
    const hl = allocator.create(HeaderList) catch unreachable;
    hl.* = HeaderList.init(allocator);
    return hl;
}

/// Free a header's key and value strings.
fn freeHeader(h: Header) void {
    freeStr(h.key);
    freeStr(h.value);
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
    current_index = Vapor.lib.getStore(usize, INDEX_KEY) orelse 0;

    // Nothing is stored until the first request is saved.
    const json = Vapor.lib.getStore([]const u8, STORAGE_KEY);
    const parsed: ?std.json.Parsed(JsonRequests) = if (json) |stored| std.json.parseFromSlice(
        JsonRequests,
        allocator,
        stored,
        .{},
    ) catch |err| blk: {
        std.log.err("Failed to parse requests: {any}", .{err});
        break :blk null;
    } else null;

    if (parsed) |p| {
        defer p.deinit();
        for (p.value.requests) |sr| {
            const hl = createHeaderList();
            for (sr.headers) |sh| {
                hl.append(.{
                    .key = dupeStr(sh.key),
                    .value = dupeStr(sh.value),
                    .enabled = sh.enabled,
                });
            }
            requests.append(.{
                .id = dupeStr(sr.id),
                .title = dupeStr(sr.title),
                .method = parseMethod(sr.method),
                .url = dupeStr(sr.url),
                .header_list = hl,
                .body = dupeStr(sr.body),
                .opened = sr.opened,
            }) catch unreachable;

            const editor = allocator.create(JsonEditor) catch unreachable;
            editor.* = JsonEditor.init();
            editor.setTextAutoFmt(requests.items[requests.items.len - 1].body);
            body_editors.append(editor) catch unreachable;
        }

        if (current_index >= requests.items.len) {
            current_index = if (requests.items.len > 0) requests.items.len - 1 else 0;
        }
        current_url = requests.items[current_index].url;
    }

    if (requests.items.len == 0) {
        _ = addRequest();
    }
}

fn parseMethod(s: []const u8) Method {
    if (std.mem.eql(u8, s, "POST")) return .POST;
    if (std.mem.eql(u8, s, "PUT")) return .PUT;
    if (std.mem.eql(u8, s, "DELETE")) return .DELETE;
    if (std.mem.eql(u8, s, "PATCH")) return .PATCH;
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
        .id = Vapor.fmtArena("{d}", .{Vapor.Kit.milliTimestamp()}, .persist),
        .title = title,
        .method = .GET,
        .url = dupeStr(""),
        .header_list = createHeaderList(),
        .body = dupeStr(""),
        .opened = true,
    }) catch unreachable;

    const editor = Vapor.arena(.persist).create(JsonEditor) catch unreachable;
    editor.* = JsonEditor.init();
    editor.text = "";
    body_editors.append(editor) catch unreachable;

    selectAndLoad(requests.items.len - 1);
    persist();
    return title;
}

pub fn duplicateRequest(index: usize) void {
    const src = requests.items[index];
    const hl = createHeaderList();
    for (src.header_list.list.items) |h| {
        hl.append(.{
            .key = dupeStr(h.key),
            .value = dupeStr(h.value),
            .enabled = h.enabled,
        });
    }
    requests.append(.{
        .id = Vapor.fmtArena("{d}", .{Vapor.Kit.milliTimestamp()}, .persist),
        .title = Vapor.fmtArena("{s} (copy)", .{src.title}, .persist),
        .method = src.method,
        .url = dupeStr(src.url),
        .header_list = hl,
        .body = dupeStr(src.body),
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
            freeStr(item.title);
            requests.items[i].title = dupeStr(new_title);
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
    freeStr(requests.items[index].url);
    requests.items[index].url = dupeStr(url);
    current_url = requests.items[index].url;
    persist();
}

pub fn updateBody(index: usize, body: []const u8) void {
    freeStr(requests.items[index].body);
    requests.items[index].body = dupeStr(body);
    persist();
}

pub fn addHeader(index: usize) void {
    requests.items[index].header_list.append(.{
        .key = dupeStr(""),
        .value = dupeStr(""),
        .enabled = true,
    });
    persist();
}

pub fn removeHeader(index: usize, header_idx: usize) void {
    const removed = requests.items[index].header_list.orderedRemove(header_idx);
    freeHeader(removed);
    persist();
}

pub fn updateHeaderKey(index: usize, header_idx: usize, key: []const u8) void {
    const h = &requests.items[index].header_list.list.items[header_idx];
    freeStr(h.key);
    h.key = dupeStr(key);
    persist();
}

pub fn updateHeaderValue(index: usize, header_idx: usize, value: []const u8) void {
    const h = &requests.items[index].header_list.list.items[header_idx];
    freeStr(h.value);
    h.value = dupeStr(value);
    persist();
}

pub fn toggleHeader(index: usize, header_idx: usize) void {
    requests.items[index].header_list.list.items[header_idx].enabled =
        !requests.items[index].header_list.list.items[header_idx].enabled;
    persist();
}

pub fn removeByTitle(name: []const u8) void {
    for (requests.items, 0..) |item, i| {
        if (std.mem.eql(u8, item.title, name)) {
            freeStr(item.title);
            freeStr(item.url);
            freeStr(item.body);
            for (item.header_list.list.items) |h| {
                freeHeader(h);
            }
            item.header_list.list.deinit(allocator);
            allocator.destroy(item.header_list);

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

pub fn indexByTitle(name: []const u8) ?usize {
    for (requests.items, 0..) |item, i| {
        if (std.mem.eql(u8, item.title, name)) return i;
    }
    return null;
}

pub fn closeOthersByTitle(name: []const u8) void {
    if (indexByTitle(name)) |selected_idx| {
        for (requests.items, 0..) |*item, i| {
            item.opened = (i == selected_idx);
        }
        selectAndLoad(selected_idx);
        persistAll();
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
        for (r.header_list.list.items) |h| {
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
