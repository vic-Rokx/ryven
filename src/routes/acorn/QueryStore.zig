const std = @import("std");
const Vapor = @import("vapor");
const SQLEditor = @import("Sqleditorpage.zig");

// ── Types ────────────────────────────────────────────────────────────

pub const Query = struct {
    id: []const u8 = "",
    title: []const u8 = "",
    sql: []const u8 = "",
    opened: bool = false,
};

const JsonQueries = struct {
    queries: []Query = &.{},
};

// ── State ────────────────────────────────────────────────────────────

var queries = Vapor.persist.array(Query);
var json_queries: JsonQueries = .{};
var current_index: usize = 0; // index into the FULL queries list
var buffer: [8192]u8 = undefined;

pub fn items() []Query {
    return queries.items;
}

pub fn count() usize {
    return queries.items.len;
}

pub fn currentIndex() usize {
    return current_index;
}

pub fn currentQuery() Query {
    return queries.items[current_index];
}

pub fn currentSql() []const u8 {
    return queries.items[current_index].sql;
}

/// Returns the index of current_index within only the opened tabs.
/// This is what the Tabs widget needs as its selected index.
pub fn currentOpenedIndex() ?usize {
    var opened_i: usize = 0;
    for (queries.items, 0..) |q, i| {
        if (!q.opened) continue;
        if (i == current_index) return opened_i;
        opened_i += 1;
    }
    return null;
}

/// Maps an index in the opened-tabs list back to the full queries index.
pub fn openedIndexToFull(opened_index: usize) ?usize {
    var opened_i: usize = 0;
    for (queries.items, 0..) |q, i| {
        if (!q.opened) continue;
        if (opened_i == opened_index) return i;
        opened_i += 1;
    }
    return null;
}

// ── Lifecycle ────────────────────────────────────────────────────────

pub fn init(allocator: std.mem.Allocator) void {
    loadFromStorage(allocator);
}

fn loadFromStorage(allocator: std.mem.Allocator) void {
    const queries_json = Vapor.lib.getStore([]const u8, "ryven.sql") orelse {
        queries.append(Query{ .id = "1", .title = "Query #1", .sql = "", .opened = true });
        current_index = 0;
        SQLEditor.editor.text = "";
        return;
    };

    current_index = Vapor.lib.getStore(usize, "ryven.query_index") orelse 0;

    const parsed: ?std.json.Parsed(JsonQueries) = std.json.parseFromSlice(
        JsonQueries,
        allocator,
        queries_json,
        .{},
    ) catch |err| blk: {
        std.log.err("Failed to parse queries: {any}", .{err});
        std.debug.print("{s}", .{queries_json});
        break :blk null;
    };

    if (parsed) |parsed_json| {
        defer parsed_json.deinit();
        json_queries = parsed_json.value;
        for (json_queries.queries) |query| {
            const title = Vapor.persist.dupe(query.title);
            const sql = Vapor.persist.dupe(query.sql);
            queries.append(.{ .title = title, .sql = sql, .opened = query.opened });
        }
        // Clamp current_index
        if (current_index >= queries.items.len) {
            current_index = if (queries.items.len > 0) queries.items.len - 1 else 0;
        }
        SQLEditor.editor.text = queries.items[current_index].sql;
    } else {
        queries.append(Query{ .id = "1", .title = "Query #1", .sql = "", .opened = true });
        current_index = 0;
        SQLEditor.editor.text = "";
    }
    // This runs at startup on every page, not only the editor's.
    SQLEditor.editor.highlight();
}

// ── Mutations ────────────────────────────────────────────────────────

fn setCurrentIndex(index: usize) void {
    current_index = index;
    Vapor.lib.store("ryven.query_index", current_index);
}

pub fn selectAndLoad(index: usize) void {
    setCurrentIndex(index);
    SQLEditor.editor.setTextAutoFmt(queries.items[index].sql);
}

pub fn updateCurrentSql(text: []const u8) void {
    Vapor.arena(.persist).free(queries.items[current_index].sql);
    queries.items[current_index].sql = Vapor.dupe(text, .persist);
    persist();
}

pub fn addQuery() []const u8 {
    const title = Vapor.fmtArena("Query #{d}", .{queries.items.len + 1}, .persist);
    queries.append(Query{ .id = "", .title = title, .sql = "", .opened = true });
    // Select the newly added query
    selectAndLoad(queries.items.len - 1);
    persist();
    return title;
}

/// Opens `sql` in a new query, selected, for the user to read and run.
pub fn addQueryWith(sql: []const u8) void {
    _ = addQuery();
    updateCurrentSql(sql);
    SQLEditor.editor.setTextAutoFmt(sql);
}

pub fn update(target: []const u8, title: []const u8) void {
    for (queries.items, 0..) |item, i| {
        if (std.mem.eql(u8, item.title, target)) {
            Vapor.persist.free(item.title);
            queries.items[i].title = Vapor.dupe(title, .persist);
            persist();
            break;
        }
    }
}

pub fn removeByTitle(name: []const u8) void {
    for (queries.items, 0..) |item, i| {
        if (std.mem.eql(u8, item.title, name)) {
            _ = queries.orderedRemove(i);

            if (queries.items.len == 0) {
                // Re-add a default query
                queries.append(Query{ .id = "1", .title = "Query #1", .sql = "", .opened = true });
                selectAndLoad(0);
            } else if (current_index >= queries.items.len) {
                selectAndLoad(queries.items.len - 1);
            } else if (current_index == i) {
                // Deleted the current one; select the one now at this position (or previous)
                const new_idx = if (i < queries.items.len) i else queries.items.len - 1;
                selectAndLoad(new_idx);
            }
            // If current_index > i, the item shifted down
            else if (current_index > i) {
                current_index -= 1;
            }
            break;
        }
    }
    persistAll();
}

pub fn closeByTitle(name: []const u8) void {
    for (queries.items, 0..) |*item, i| {
        if (std.mem.eql(u8, item.title, name)) {
            item.opened = false;

            // If we closed the currently selected query, find the nearest opened one
            if (current_index == i) {
                if (findNearestOpened(i)) |new_idx| {
                    selectAndLoad(new_idx);
                } else {
                    // Nothing is opened — open the first query as fallback
                    queries.items[0].opened = true;
                    selectAndLoad(0);
                }
            }

            persistAll();
            break;
        }
    }
}

/// Find the nearest opened query to `from`, preferring before then after.
fn findNearestOpened(from: usize) ?usize {
    // Search backward
    if (from > 0) {
        var j: usize = from - 1;
        while (true) {
            if (queries.items[j].opened) return j;
            if (j == 0) break;
            j -= 1;
        }
    }
    // Search forward
    var j: usize = from + 1;
    while (j < queries.items.len) : (j += 1) {
        if (queries.items[j].opened) return j;
    }
    return null;
}

pub fn selectByTitle(name: []const u8) void {
    for (queries.items, 0..) |*item, i| {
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
        queries.items[full_idx].opened = true;
        selectAndLoad(full_idx);
        persist();
    }
}

// ── Derived Lists ────────────────────────────────────────────────────

/// Returns titles of opened queries (for the tab bar).
pub fn openedTitles() [][]const u8 {
    var result = Vapor.frame.array([]const u8);
    for (queries.items) |q| {
        if (q.opened) {
            result.append(q.title);
        }
    }
    return result.items;
}

/// Returns all titles (for the sidebar list).
pub fn allTitles() [][]const u8 {
    var result = Vapor.Array([]const u8).init(Vapor.arena(.frame));
    for (queries.items) |q| {
        result.append(q.title) catch unreachable;
    }
    return result.items;
}

// ── Persistence Helpers ──────────────────────────────────────────────

fn persist() void {
    json_queries.queries = queries.items;
    var writer = std.Io.Writer.fixed(&buffer);
    std.json.Stringify.value(json_queries, .{}, &writer) catch |err| {
        std.log.err("Failed to stringify queries: {any}", .{err});
        return;
    };
    writer.flush() catch |err| {
        std.log.err("Failed to flush queries: {any}", .{err});
        return;
    };
    Vapor.lib.store("ryven.sql", writer.buffer[0..writer.end]);
}

fn persistAll() void {
    persist();
    Vapor.lib.store("ryven.query_index", current_index);
}
