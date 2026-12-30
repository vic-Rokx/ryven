const std = @import("std");
const Vapor = @import("vapor");
const Row = Vapor.Row;
const Text = Vapor.Text;
const TextArea = Vapor.TextArea;
const SQLHighlighter = @import("sql_syntax_highlighter.zig").SQLHighlighter;
const CoalescedSpan = @import("sql_syntax_highlighter.zig").CoalescedSpan;
const TokenType = @import("sql_syntax_highlighter.zig").TokenType;
const sql_autocomplete = @import("sql_autocomplete.zig");
const SQLAutoComplete = sql_autocomplete.SQLAutoComplete;
pub const SuggestionKind = sql_autocomplete.SuggestionKind;
pub const Suggestion = sql_autocomplete.Suggestion;
const Icon = Vapor.Icon;

const auto_close_pairs = [_]AutoClosePair{
    .{ .open = '(', .close = ')' },
    .{ .open = '{', .close = '}' },
    .{ .open = '[', .close = ']' },
    .{ .open = '"', .close = '"' },
    .{ .open = '\'', .close = '\'' },
};

const SQLEditor = @This();
highlighter: SQLHighlighter = undefined,
autocomplete: SQLAutoComplete = undefined,

line_height: f32 = 22.5,
container_height: f32 = 22.5 * 12,
buffer: std.array_list.Managed(u8) = undefined,
text: []const u8 = "",
on_change: ?*const fn (evt: *Vapor.Event) void = null,

indent_buffer: [8192]u8 = undefined,
holding_meta: bool = false,
holding_ctrl: bool = false,
holding_shift: bool = false,

char_width: f32 = 8.7,
line_number_width: f32 = 36,
editor_padding_top: f32 = 12,
editor_padding_left: f32 = 12,
drag: Vapor.Draggable = .{ .on_drag = onDrag },

editor_container: Vapor.Element = .{},
text_area: Vapor.Element = .{},
new_cursor_pos: usize = 0,
binded_highlighter: Vapor.Element = .{},
code: Vapor.Element = .{},
copied: bool = false,
last_time: i64 = 0,
size: f32 = 128 + 256,
container: Vapor.Element = .{},

const AutoClosePair = struct { open: u8, close: u8 };

fn getClosingChar(c: u8) ?u8 {
    for (auto_close_pairs) |pair| {
        if (pair.open == c) return pair.close;
    }
    return null;
}

fn isClosingChar(c: u8) bool {
    for (auto_close_pairs) |pair| {
        if (pair.close == c) return true;
    }
    return false;
}

pub fn init() SQLEditor {
    const allocator = Vapor.arena(.persist);
    var editor = SQLEditor{
        .highlighter = SQLHighlighter.init(allocator),
        .autocomplete = SQLAutoComplete.init(allocator),
        .buffer = std.array_list.Managed(u8).init(allocator),
    };
    editor.setText("");
    return editor;
}

// ============================================================================
// Custom Autocomplete API
// ============================================================================

/// Add a single custom suggestion (database, schema, table, column, etc.).
pub fn addSuggestion(self: *SQLEditor, text: []const u8, kind: SuggestionKind, detail: ?[]const u8) void {
    self.autocomplete.addCustomEntry(text, kind, detail);
}

/// Add many custom suggestions at once.
pub fn addSuggestions(self: *SQLEditor, entries: []const Suggestion) void {
    self.autocomplete.addCustomEntries(entries);
}

/// Add database names to autocomplete.
pub fn addDatabases(self: *SQLEditor, names: []const []const u8) void {
    for (names) |name| {
        self.autocomplete.addCustomEntry(name, .database, "Database");
    }
}

/// Add schema names to autocomplete.
pub fn addSchemas(self: *SQLEditor, names: []const []const u8) void {
    for (names) |name| {
        self.autocomplete.addCustomEntry(name, .schema, "Schema");
    }
}

/// Add table names to autocomplete.
pub fn addTables(self: *SQLEditor, names: []const []const u8) void {
    for (names) |name| {
        self.autocomplete.addCustomEntry(name, .table, "Table");
    }
}

/// Add column names to autocomplete.
pub fn addColumns(self: *SQLEditor, names: []const []const u8) void {
    for (names) |name| {
        self.autocomplete.addCustomEntry(name, .column, "Column");
    }
}

/// Clear all custom suggestions.
pub fn clearSuggestions(self: *SQLEditor) void {
    self.autocomplete.clearCustomEntries();
}

/// Clear only custom suggestions of a specific kind (e.g. .table, .column).
pub fn clearSuggestionsByKind(self: *SQLEditor, kind: SuggestionKind) void {
    self.autocomplete.clearCustomEntriesByKind(kind);
}

// ============================================================================
// Text Buffer Management
// ============================================================================

fn setText(self: *SQLEditor, new_text: []const u8) void {
    self.buffer.clearRetainingCapacity();
    self.buffer.appendSlice(new_text) catch unreachable;
    self.text = self.buffer.items;
}

/// Safe version for when new_text might alias self.buffer (e.g. self.text).
fn setTextFromSelf(self: *SQLEditor, new_text: []const u8) void {
    const source = std.fmt.allocPrint(Vapor.arena(.frame), "{s}", .{new_text}) catch unreachable;
    self.setText(source);
}

// ============================================================================
// Core
// ============================================================================

pub fn throttle(self: *SQLEditor, delay: i64) bool {
    const current_time = Vapor.Kit.milliTimestamp();
    if (current_time - self.last_time < delay) return true;
    self.last_time = current_time;
    return false;
}

fn onChange(self: *SQLEditor, evt: *Vapor.Event) void {
    if (self.throttle(16)) return;
    self.setText(evt.text());
    self.recompile();
    Vapor.onLayout(updateHeight, .{self});
    Vapor.onLayout(updateAutocomplete, .{self});
    if (self.on_change) |callback| callback(evt);
}

pub fn parse(self: *SQLEditor) void {
    self.highlight();
    Vapor.onLayout(updateHeight, .{self});
}

/// Parses the text for highlighting without resizing the text area, for
/// when the editor may not be on the page; the text area sizes itself
/// when it mounts.
pub fn highlight(self: *SQLEditor) void {
    self.highlighter.parse(self.text) catch unreachable;
    self.highlighter.validateSQL() catch unreachable;
}

pub fn recompile(self: *SQLEditor) void {
    self.highlighter.recompile(self.text) catch unreachable;
    self.highlighter.validateSQL() catch unreachable;
}

// ============================================================================
// Auto-Format
// ============================================================================

pub fn setTextAutoFmt(self: *SQLEditor, raw: []const u8) void {
    const safe = std.fmt.allocPrint(Vapor.arena(.frame), "{s}", .{raw}) catch unreachable;
    self.setText(safe);
    self.parse();
}

fn onPaste(self: *SQLEditor) void {
    self.setTextAutoFmt(self.text);
    const sh = self.text_area.scrollHeight();
    self.text_area.mutateAttribute(.{ .height = .{ .value = sh, .unit = .px } });
    self.editor_container.scrollTo(.{ .top = self.text_area.scrollHeight() });
}

fn updateHeight(self: *SQLEditor) void {
    const sh = self.text_area.scrollHeight();
    self.text_area.mutateAttribute(.{ .height = .{ .value = sh, .unit = .px } });
}

// ============================================================================
// Autocomplete
// ============================================================================

fn getCursorScreenPosition(self: *SQLEditor, cursor_pos: usize) struct { x: f32, y: f32 } {
    const bounded = @min(cursor_pos, self.text.len);
    var line: usize = 0;
    var col: usize = 0;
    for (self.text[0..bounded]) |c| {
        if (c == '\n') {
            line += 1;
            col = 0;
        } else {
            col += 1;
        }
    }
    return .{
        .x = @as(f32, @floatFromInt(col)) * self.char_width + self.line_number_width,
        .y = @as(f32, @floatFromInt(line)) * self.line_height + self.editor_padding_top,
    };
}

fn updateAutocomplete(self: *SQLEditor) void {
    self.showCaret();
    const cursor_pos = self.text_area.cursorPosition();
    const pos = self.getCursorScreenPosition(cursor_pos);
    var x = pos.x;
    if (self.editor_container.getBoundingClientRect()) |view| if (self.code.getBoundingClientRect()) |code| {
        // In view, also at the end of a long line.
        const left = view.left - code.left;
        x = @max(left, @min(x, left + view.width - SQLAutoComplete.dropdown_width - 8));
    };
    self.autocomplete.show(self.text, cursor_pos, x, pos.y);
    // The page was drawn before this; without another render the list would
    // show with the next key.
    Vapor.cycle();
}

fn acceptSuggestion(self: *SQLEditor) void {
    const insert_text = self.autocomplete.getInsertText() orelse return;
    const partial_start = self.autocomplete.getPartialStart();
    const cursor_pos = self.text_area.cursorPosition();
    const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{
        self.text[0..partial_start],
        insert_text,
        self.text[cursor_pos..],
    }) catch unreachable;
    self.setText(total);
    self.new_cursor_pos = partial_start + insert_text.len;
    self.autocomplete.hide();
    self.recompile();
    Vapor.onLayout(updateCursorPosition, .{self});
}

// ============================================================================
// Key Handling
// ============================================================================

fn onKeyDown(self: *SQLEditor, evt: *Vapor.Event) void {
    const key = evt.key();

    // Autocomplete navigation takes priority when visible
    if (self.autocomplete.visible) {
        if (std.mem.eql(u8, key, "ArrowUp")) {
            evt.preventDefault();
            self.autocomplete.moveUp();
            return;
        } else if (std.mem.eql(u8, key, "ArrowDown")) {
            evt.preventDefault();
            self.autocomplete.moveDown();
            return;
        } else if (std.mem.eql(u8, key, "Enter") or std.mem.eql(u8, key, "Tab")) {
            if (self.autocomplete.getSelected() != null) {
                evt.preventDefault();
                self.acceptSuggestion();
                return;
            }
        } else if (std.mem.eql(u8, key, "Escape")) {
            evt.preventDefault();
            self.autocomplete.hide();
            return;
        }
    }

    const format_hotkey = (self.holding_meta or self.holding_ctrl) and evt.shiftKey() and (std.mem.eql(u8, key, "f") or std.mem.eql(u8, key, "F"));
    const paste_hotkey = (self.holding_meta or self.holding_ctrl) and std.ascii.eqlIgnoreCase(key, "v");

    if (paste_hotkey) {
        Vapor.onLayout(onPaste, .{self});
        return;
    } else if (format_hotkey) {
        evt.preventDefault();
        self.setTextAutoFmt(self.text);
        if (self.on_change) |callback| callback(evt);
    } else if (std.mem.eql(u8, key, "Enter")) {
        evt.preventDefault();
        self.handleEnter();
    } else if (std.mem.eql(u8, key, "Tab")) {
        evt.preventDefault();
        self.handleTab(evt.shiftKey());
    } else if (std.mem.eql(u8, key, "Meta")) {
        self.holding_meta = true;
    } else if (std.mem.eql(u8, key, "Control")) {
        self.holding_ctrl = true;
    } else if (std.mem.eql(u8, key, "Shift")) {
        self.holding_shift = true;
    } else if (std.mem.eql(u8, key, "Escape")) {
        self.autocomplete.hide();
    } else if ((std.mem.eql(u8, key, "/") or std.mem.eql(u8, key, "?")) and self.holding_meta) {
        self.toggleLineComment(evt);
    } else if (std.mem.eql(u8, key, "d") and self.holding_meta) {
        evt.preventDefault();
        self.duplicateLine();
    } else if (std.mem.eql(u8, key, "k") and self.holding_meta) {
        evt.preventDefault();
        self.deleteLine();
    } else if (std.mem.eql(u8, key, "ArrowUp") and self.holding_meta and evt.altKey()) {
        evt.preventDefault();
        self.moveLineUp();
    } else if (std.mem.eql(u8, key, "ArrowDown") and self.holding_meta and evt.altKey()) {
        evt.preventDefault();
        self.moveLineDown();
    } else if (key.len == 1 and getClosingChar(key[0]) != null) {
        evt.preventDefault();
        const open = key[0];
        const close = getClosingChar(open).?;
        self.insertAutoClosePair(open, close);
    } else if (key.len == 1 and isClosingChar(key[0]) and key[0] != '"' and key[0] != '\'') {
        if (self.trySkipClosingChar(key[0])) {
            evt.preventDefault();
        }
    } else if (std.mem.eql(u8, key, "Backspace")) {
        if (self.tryDeletePair()) {
            evt.preventDefault();
        }
    }

    Vapor.onLayout(updateHeight, .{self});
}

fn onKeyUp(self: *SQLEditor, evt: *Vapor.Event) void {
    const key = evt.key();
    if (std.mem.eql(u8, key, "Meta")) {
        self.holding_meta = false;
    } else if (std.mem.eql(u8, key, "Control")) {
        self.holding_ctrl = false;
    } else if (std.mem.eql(u8, key, "Shift")) {
        self.holding_shift = false;
    }
}

// ============================================================================
// SQL-Aware Auto-Indent
// ============================================================================

fn endsWithKeyword(trimmed: []const u8, keyword: []const u8) bool {
    if (trimmed.len < keyword.len) return false;
    const suffix = trimmed[trimmed.len - keyword.len ..];
    if (!std.ascii.eqlIgnoreCase(suffix, keyword)) return false;
    if (trimmed.len == keyword.len) return true;
    const before = trimmed[trimmed.len - keyword.len - 1];
    return before == ' ' or before == '\t' or before == '(';
}

fn shouldAddSQLIndent(trimmed: []const u8) bool {
    if (trimmed.len == 0) return false;
    const last = trimmed[trimmed.len - 1];
    if (last == '(' or last == '{' or last == '[') return true;

    const sql_keywords = [_][]const u8{
        "SELECT",    "FROM",       "WHERE",     "JOIN",       "INNER JOIN",
        "LEFT JOIN", "RIGHT JOIN", "FULL JOIN", "CROSS JOIN", "ON",
        "SET",       "VALUES",     "INTO",      "BEGIN",      "CASE",
        "WHEN",      "THEN",       "ELSE",      "HAVING",     "ORDER BY",
        "GROUP BY",  "UNION",      "UNION ALL", "AS",
    };

    for (sql_keywords) |kw| {
        if (endsWithKeyword(trimmed, kw)) return true;
    }
    return false;
}

// ============================================================================
// Editor Functions
// ============================================================================

fn toggleLineComment(self: *SQLEditor, evt: *Vapor.Event) void {
    const selection = self.text_area.selection() orelse return;
    if (selection.start == selection.end) {
        self.toggleSingleLineComment(evt);
        return;
    }

    const line_start = if (std.mem.lastIndexOf(u8, self.text[0..selection.start], "\n")) |pos| pos + 1 else 0;
    const line_end = if (std.mem.indexOfPos(u8, self.text, selection.end, "\n")) |pos| pos else self.text.len;
    const selected_block = self.text[line_start..line_end];

    var all_commented = true;
    var check_iter = std.mem.splitSequence(u8, selected_block, "\n");
    while (check_iter.next()) |line| {
        const trimmed = std.mem.trimStart(u8, line, " \t");
        if (trimmed.len > 0 and !std.mem.startsWith(u8, trimmed, "--")) {
            all_commented = false;
            break;
        }
    }

    var result = std.array_list.Managed(u8).init(Vapor.arena(.frame));
    var iter = std.mem.splitSequence(u8, selected_block, "\n");
    var first = true;

    while (iter.next()) |line| {
        if (!first) result.append('\n') catch unreachable;
        first = false;

        if (all_commented) {
            var cs: usize = 0;
            for (line) |c| {
                if (c == ' ' or c == '\t') {
                    cs += 1;
                } else break;
            }
            const content = line[cs..];
            if (std.mem.startsWith(u8, content, "-- ")) {
                result.appendSlice(line[0..cs]) catch unreachable;
                result.appendSlice(content[3..]) catch unreachable;
            } else if (std.mem.startsWith(u8, content, "--")) {
                result.appendSlice(line[0..cs]) catch unreachable;
                result.appendSlice(content[2..]) catch unreachable;
            } else {
                result.appendSlice(line) catch unreachable;
            }
        } else {
            if (line.len == 0) continue;
            var cs: usize = 0;
            for (line) |c| {
                if (c == ' ' or c == '\t') {
                    cs += 1;
                } else break;
            }
            result.appendSlice(line[0..cs]) catch unreachable;
            result.appendSlice("-- ") catch unreachable;
            result.appendSlice(line[cs..]) catch unreachable;
        }
    }

    self.replaceText(line_start, line_end, result.items);
    self.new_cursor_pos = line_start + result.items.len;
    self.recompile();
    Vapor.onLayout(updateCursorPosition, .{self});
}

fn toggleSingleLineComment(self: *SQLEditor, _: *Vapor.Event) void {
    const cursor_pos = self.text_area.cursorPosition();
    const line_bounds = self.getLineBounds(cursor_pos);
    const line = self.text[line_bounds.start..line_bounds.end];

    var content_start: usize = 0;
    for (line) |c| {
        if (c == ' ' or c == '\t') {
            content_start += 1;
        } else break;
    }
    const content = line[content_start..];
    var result: []const u8 = undefined;

    if (std.mem.startsWith(u8, content, "-- ")) {
        result = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}", .{ line[0..content_start], content[3..] }) catch unreachable;
        self.new_cursor_pos = if (cursor_pos >= 3) cursor_pos - 3 else cursor_pos;
    } else if (std.mem.startsWith(u8, content, "--")) {
        result = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}", .{ line[0..content_start], content[2..] }) catch unreachable;
        self.new_cursor_pos = if (cursor_pos >= 2) cursor_pos - 2 else cursor_pos;
    } else {
        result = std.fmt.allocPrint(Vapor.arena(.frame), "{s}-- {s}", .{ line[0..content_start], content }) catch unreachable;
        self.new_cursor_pos = cursor_pos + 3;
    }

    self.replaceText(line_bounds.start, line_bounds.end, result);
    self.recompile();
    Vapor.onLayout(updateCursorPosition, .{self});
}

fn insertAutoClosePair(self: *SQLEditor, open: u8, close: u8) void {
    const cursor_pos = self.text_area.cursorPosition();
    const selection = self.text_area.selection() orelse return;

    if (selection.start != selection.end) {
        const selected = self.text[selection.start..selection.end];
        const wrapped = std.fmt.allocPrint(Vapor.arena(.frame), "{c}{s}{c}", .{ open, selected, close }) catch unreachable;
        const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{ self.text[0..selection.start], wrapped, self.text[selection.end..] }) catch unreachable;
        self.setText(total);
        self.new_cursor_pos = selection.start + wrapped.len;
    } else {
        if (open == close and cursor_pos < self.text.len and self.text[cursor_pos] == close) {
            self.new_cursor_pos = cursor_pos + 1;
            Vapor.onLayout(updateCursorPosition, .{self});
            return;
        }
        const pair = std.fmt.allocPrint(Vapor.arena(.frame), "{c}{c}", .{ open, close }) catch unreachable;
        const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{ self.text[0..cursor_pos], pair, self.text[cursor_pos..] }) catch unreachable;
        self.setText(total);
        self.new_cursor_pos = cursor_pos + 1;
    }
    self.recompile();
    Vapor.onLayout(updateCursorPosition, .{self});
}

fn trySkipClosingChar(self: *SQLEditor, close: u8) bool {
    const cursor_pos = self.text_area.cursorPosition();
    if (cursor_pos < self.text.len and self.text[cursor_pos] == close) {
        self.new_cursor_pos = cursor_pos + 1;
        Vapor.onLayout(updateCursorPosition, .{self});
        return true;
    }
    return false;
}

fn tryDeletePair(self: *SQLEditor) bool {
    const cursor_pos = self.text_area.cursorPosition();
    if (cursor_pos == 0 or cursor_pos >= self.text.len) return false;
    const before = self.text[cursor_pos - 1];
    const after = self.text[cursor_pos];

    for (auto_close_pairs) |pair| {
        if (before == pair.open and after == pair.close) {
            const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}", .{ self.text[0 .. cursor_pos - 1], self.text[cursor_pos + 1 ..] }) catch unreachable;
            self.setText(total);
            self.new_cursor_pos = cursor_pos - 1;
            self.recompile();
            Vapor.onLayout(updateCursorPosition, .{self});
            return true;
        }
    }
    return false;
}

fn handleEnter(self: *SQLEditor) void {
    const cursor_pos = self.text_area.cursorPosition();
    const line_start = std.mem.lastIndexOf(u8, self.text[0..cursor_pos], "\n") orelse 0;
    const actual_line_start = if (line_start == 0) 0 else line_start + 1;
    const current_line = self.text[actual_line_start..cursor_pos];

    var indent_count: usize = 0;
    for (current_line) |c| {
        if (c == ' ' or c == '\t') {
            indent_count += 1;
        } else break;
    }

    const trimmed = std.mem.trim(u8, current_line, " \t");
    var extra_indent: usize = 0;
    if (shouldAddSQLIndent(trimmed)) {
        extra_indent = 2;
    }

    const char_before = if (cursor_pos > 0) self.text[cursor_pos - 1] else @as(u8, 0);
    const char_after = if (cursor_pos < self.text.len) self.text[cursor_pos] else @as(u8, 0);
    const between_pair = (char_before == '(' and char_after == ')') or
        (char_before == '{' and char_after == '}') or
        (char_before == '[' and char_after == ']');

    const total_indent = indent_count + extra_indent;
    @memset(self.indent_buffer[0..total_indent], ' ');

    if (between_pair) {
        @memset(self.indent_buffer[total_indent .. total_indent + indent_count], ' ');
        const insert = std.fmt.allocPrint(Vapor.arena(.frame), "\n{s}\n{s}", .{
            self.indent_buffer[0..total_indent],
            self.indent_buffer[0..indent_count],
        }) catch unreachable;
        self.new_cursor_pos = cursor_pos + 1 + total_indent;
        const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{ self.text[0..cursor_pos], insert, self.text[cursor_pos..] }) catch unreachable;
        self.setText(total);
    } else {
        const insert = std.fmt.allocPrint(Vapor.arena(.frame), "\n{s}", .{self.indent_buffer[0..total_indent]}) catch unreachable;
        self.new_cursor_pos = cursor_pos + insert.len;
        const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}{s}", .{ self.text[0..actual_line_start], current_line, insert, self.text[cursor_pos..] }) catch unreachable;
        self.setText(total);
    }

    self.recompile();
    Vapor.onLayout(updateCursorPosition, .{self});
}

fn handleTab(self: *SQLEditor, shift: bool) void {
    const cursor_pos = self.text_area.cursorPosition();
    const selection = self.text_area.selection() orelse return;

    if (selection.start != selection.end) {
        if (shift) self.handleOutdent(selection.start, selection.end) else self.handleIndent(selection.start, selection.end);
    } else {
        if (shift) {
            self.outdentCurrentLine();
        } else {
            const indent = "  ";
            const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{ self.text[0..cursor_pos], indent, self.text[cursor_pos..] }) catch unreachable;
            self.setText(total);
            self.new_cursor_pos = cursor_pos + indent.len;
            self.recompile();
            Vapor.onLayout(updateCursorPosition, .{self});
        }
    }
}

fn handleIndent(self: *SQLEditor, start: usize, end: usize) void {
    const line_start = if (std.mem.lastIndexOf(u8, self.text[0..start], "\n")) |pos| pos + 1 else 0;
    const line_end = std.mem.indexOf(u8, self.text[end..], "\n") orelse self.text.len;
    const actual_end = end + line_end;
    var result = std.array_list.Managed(u8).init(Vapor.arena(.frame));
    var line_iter = std.mem.splitSequence(u8, self.text[line_start..actual_end], "\n");
    var first = true;
    while (line_iter.next()) |line| {
        if (!first) result.append('\n') catch unreachable;
        first = false;
        if (line.len > 0) result.appendSlice("  ") catch unreachable;
        result.appendSlice(line) catch unreachable;
    }
    const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{ self.text[0..line_start], result.items, self.text[actual_end..] }) catch unreachable;
    self.setText(total);
    self.new_cursor_pos = start + 2;
    self.recompile();
    Vapor.onLayout(updateCursorPosition, .{self});
}

fn handleOutdent(self: *SQLEditor, start: usize, end: usize) void {
    const line_start = if (std.mem.lastIndexOf(u8, self.text[0..start], "\n")) |pos| pos + 1 else 0;
    const line_end = std.mem.indexOf(u8, self.text[end..], "\n") orelse self.text.len;
    const actual_end = end + line_end;
    var result = std.array_list.Managed(u8).init(Vapor.arena(.frame));
    var line_iter = std.mem.splitSequence(u8, self.text[line_start..actual_end], "\n");
    var first = true;
    while (line_iter.next()) |line| {
        if (!first) result.append('\n') catch unreachable;
        first = false;
        var skip: usize = 0;
        if (line.len > 0 and line[0] == ' ') {
            skip = 1;
            if (line.len > 1 and line[1] == ' ') skip = 2;
        }
        result.appendSlice(line[skip..]) catch unreachable;
    }
    const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{ self.text[0..line_start], result.items, self.text[actual_end..] }) catch unreachable;
    self.setText(total);
    self.new_cursor_pos = if (start >= 2) start - 2 else start;
    self.recompile();
    Vapor.onLayout(updateCursorPosition, .{self});
}

fn outdentCurrentLine(self: *SQLEditor) void {
    const cursor_pos = self.text_area.cursorPosition();
    const line_bounds = self.getLineBounds(cursor_pos);
    const line = self.text[line_bounds.start..line_bounds.end];
    var skip: usize = 0;
    if (line.len > 0 and line[0] == ' ') {
        skip = 1;
        if (line.len > 1 and line[1] == ' ') skip = 2;
    }
    const outdented = line[skip..];
    const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{ self.text[0..line_bounds.start], outdented, self.text[line_bounds.end..] }) catch unreachable;
    self.setText(total);
    self.new_cursor_pos = if (cursor_pos >= skip) cursor_pos - skip else cursor_pos;
    self.recompile();
    Vapor.onLayout(updateCursorPosition, .{self});
}

const LineBounds = struct { start: usize, end: usize };

fn getLineBounds(self: *SQLEditor, cursor_pos: usize) LineBounds {
    const line_start = if (std.mem.lastIndexOf(u8, self.text[0..cursor_pos], "\n")) |pos| pos + 1 else 0;
    const line_end = std.mem.indexOfPos(u8, self.text, cursor_pos, "\n") orelse self.text.len;
    return .{ .start = line_start, .end = line_end };
}

fn moveLineUp(self: *SQLEditor) void {
    const cursor_pos = self.text_area.cursorPosition();
    const line_bounds = self.getLineBounds(cursor_pos);
    if (line_bounds.start == 0) return;
    const prev_line_end = line_bounds.start - 1;
    const prev_line_start = if (std.mem.lastIndexOf(u8, self.text[0..prev_line_end], "\n")) |pos| pos + 1 else 0;
    const current_line = self.text[line_bounds.start..line_bounds.end];
    const prev_line = self.text[prev_line_start..prev_line_end];
    const swapped = std.fmt.allocPrint(Vapor.arena(.frame), "{s}\n{s}", .{ current_line, prev_line }) catch unreachable;
    const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{ self.text[0..prev_line_start], swapped, self.text[line_bounds.end..] }) catch unreachable;
    self.setText(total);
    self.new_cursor_pos = prev_line_start + (cursor_pos - line_bounds.start);
    self.recompile();
    Vapor.onLayout(updateCursorPosition, .{self});
}

fn moveLineDown(self: *SQLEditor) void {
    const cursor_pos = self.text_area.cursorPosition();
    const line_bounds = self.getLineBounds(cursor_pos);
    if (line_bounds.end >= self.text.len) return;
    const next_line_start = line_bounds.end + 1;
    const next_line_end = std.mem.indexOfPos(u8, self.text, next_line_start, "\n") orelse self.text.len;
    const current_line = self.text[line_bounds.start..line_bounds.end];
    const next_line = self.text[next_line_start..next_line_end];
    const swapped = std.fmt.allocPrint(Vapor.arena(.frame), "{s}\n{s}", .{ next_line, current_line }) catch unreachable;
    const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{ self.text[0..line_bounds.start], swapped, self.text[next_line_end..] }) catch unreachable;
    self.setText(total);
    self.new_cursor_pos = next_line_start + next_line.len + 1 + (cursor_pos - line_bounds.start);
    self.recompile();
    Vapor.onLayout(updateCursorPosition, .{self});
}

fn duplicateLine(self: *SQLEditor) void {
    const cursor_pos = self.text_area.cursorPosition();
    const line_bounds = self.getLineBounds(cursor_pos);
    const line = self.text[line_bounds.start..line_bounds.end];
    const duplicated = std.fmt.allocPrint(Vapor.arena(.frame), "{s}\n{s}", .{ line, line }) catch unreachable;
    const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{ self.text[0..line_bounds.start], duplicated, self.text[line_bounds.end..] }) catch unreachable;
    self.setText(total);
    self.new_cursor_pos = line_bounds.end + 1 + (cursor_pos - line_bounds.start);
    self.recompile();
    Vapor.onLayout(updateCursorPosition, .{self});
}

fn deleteLine(self: *SQLEditor) void {
    const cursor_pos = self.text_area.cursorPosition();
    const line_bounds = self.getLineBounds(cursor_pos);
    const delete_end = if (line_bounds.end < self.text.len) line_bounds.end + 1 else line_bounds.end;
    const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}", .{ self.text[0..line_bounds.start], self.text[delete_end..] }) catch unreachable;
    self.setText(total);
    self.new_cursor_pos = line_bounds.start;
    self.recompile();
    Vapor.onLayout(updateCursorPosition, .{self});
}

fn updateCursorPosition(self: *SQLEditor) void {
    self.text_area.setCursorPosition(self.new_cursor_pos);
    const cursor_pos = self.new_cursor_pos;
    const text_before_cursor = self.text[0..cursor_pos];
    var line_count: usize = 1;
    for (text_before_cursor) |c| {
        if (c == '\n') line_count += 1;
    }
    const cursor_top = @as(f32, @floatFromInt(line_count - 1)) * self.line_height;
    const current_scroll: f32 = self.editor_container.scrollTop();
    const viewport_height: f32 = self.container_height - 48;
    const padding = self.line_height * 2;
    if (cursor_top > current_scroll + viewport_height - padding) {
        const new_scroll = cursor_top + padding - viewport_height;
        self.text_area.scrollToTop(new_scroll);
    } else if (cursor_top < current_scroll + padding) {
        const new_scroll = @max(0, cursor_top - padding);
        self.text_area.scrollToTop(new_scroll);
    }
    self.showCaret();
}

/// Scrolls sideways to the caret. The browser does so for a typed letter, but
/// not for what is pasted or put in by the editor.
fn showCaret(self: *SQLEditor) void {
    const view = self.editor_container.getBoundingClientRect() orelse return;
    const code = self.code.getBoundingClientRect() orelse return;
    if (code.width <= view.width + 1) return;

    // The code is as wide as its longest line, and what is beside that: the
    // padding, and before it the line numbers.
    const before: f32 = 60;
    const after: f32 = 24;
    const letter = (code.width - before - after) / @as(f32, @floatFromInt(@max(1, longestLine(self.text))));
    const cursor_pos = @min(self.text_area.cursorPosition(), self.text.len);
    const line_start = if (std.mem.lastIndexOfScalar(u8, self.text[0..cursor_pos], '\n')) |at| at + 1 else 0;
    const caret = before + letter * @as(f32, @floatFromInt(longestLine(self.text[line_start..cursor_pos])));

    const left = view.left - code.left;
    const margin = letter * 3;
    if (caret + margin > left + view.width) {
        self.editor_container.scrollLeft(@intFromFloat(caret + margin - view.width));
    } else if (caret - before < left) {
        self.editor_container.scrollLeft(@intFromFloat(@max(0, caret - before - margin)));
    }
}

/// The columns of the longest line.
fn longestLine(text: []const u8) usize {
    var longest: usize = 0;
    var column: usize = 0;
    for (text) |c| {
        switch (c) {
            '\n' => column = 0,
            '\t' => column += 8 - column % 8,
            // The rest of a letter of more bytes.
            0x80...0xBF => {},
            else => column += 1,
        }
        longest = @max(longest, column);
    }
    return longest;
}

fn replaceText(self: *SQLEditor, start: usize, end: usize, replacement: []const u8) void {
    self.text_area.replaceRange(start, end, replacement);
    self.recompile();
}

fn copy(self: *SQLEditor) void {
    Vapor.Clipboard.copy(self.text);
    self.copied = true;
    Vapor.timeout(Vapor.fmtln("sql_editor_copy_{x}", .{@intFromPtr(self)}), 1000, toggleCopyIcon, .{self});
}

fn toggleCopyIcon(self: *SQLEditor) void {
    self.copied = false;
}

fn onDrag(draggable: *Vapor.Draggable, _: *Vapor.Event) void {
    const self: *SQLEditor = @alignCast(@fieldParentPtr("drag", draggable));
    self.size += draggable.movement_y;
    self.container.mutateAttribute(.{ .height = .{ .value = self.size, .unit = .px } });
}

// ============================================================================
// Error Gutter
// ============================================================================

fn renderErrorGutter(self: *SQLEditor) void {
    var itr = self.highlighter.errors.iterator();
    while (itr.next()) |entry| {
        const err = entry.value_ptr;
        if (err.line == 0) continue;
        const y = @as(f32, @floatFromInt(err.line - 1)) * self.line_height + self.editor_padding_top + 7;
        Row()
            .pos(.tl(.px(y), .px(4), .absolute))
            .size(.squarePx(8))
            .radius(.all(4))
            .background(.hex("#f44747"))
            .children({});
    }
}

// ============================================================================
// Render
// ============================================================================

fn onMount(self: *SQLEditor) void {
    const sh = self.text_area.scrollHeight();
    self.text_area.mutateAttribute(.{ .height = .{ .value = sh, .unit = .px } });
}

/// As the highlighter's, so the caret stands in the letters it is drawn over.
fn fontSize() u8 {
    return if (Vapor.isMobile()) 16 else 15;
}

pub fn render(self: *SQLEditor) void {
    Vapor.Stack()
        .height(.px(self.size))
        .width(.percent(100))
        .pos(.relative)
        .ref(&self.container)
        .children({
        // Header bar
        Row()
            .width(.percent(100))
            .padding(.horizontal(12))
            .height(.px(48))
            .background(.hex("#1e1e1e"))
            .layout(.x_between_center)
            .children({
            Row().layout(.left_center).spacing(12).children({
                Text("SQL")
                    .font(16, 600, .white)
                    .end();
            });
            Vapor.Button(copy, .{self})
                .ariaLabel("copy-sql-button")
                .textColor(.palette(.disabled))
                .size(.squarePx(22))
                .background(.transparent)
                .duration(100)
                .pointer()
                .hoverText(.white)
                .center()
                .children({
                if (self.copied) {
                    Icon(.check)
                        .fontSize(16)
                        .end();
                } else {
                    Icon(.clipboard)
                        .fontSize(16)
                        .end();
                }
            });
        });

        Row()
            .width(.percent(100))
            .height(.grow)
            .background(.hex("#282828"))
            .children({
            Row()
                .ref(&self.editor_container)
                .width(.percent(100))
                .height(.percent(100))
                .pos(.relative)
                .layout(.center)
                .spacing(16)
                .background(.hex("#282828"))
                .scroll(.scroll())
                .children({
                // The code, as wide as its longest line, which the editor
                // scrolls to. The text area over it is as wide: a narrower one
                // would scroll by itself, away from the coloured text.
                Row()
                    .ref(&self.code)
                    .minWidth(.percent(100))
                    .pos(.tl(.percent(0), .percent(0), .absolute))
                    .children({
                    // Layer 1: Syntax highlighted background (includes line numbers)
                    Row()
                        .ref(&self.binded_highlighter)
                        .width(.percent(100))
                        .padding(.horizontal(12))
                        .children({
                        self.highlighter.render() catch unreachable;
                    });
                    // Layer 2: Error gutter markers
                    Row()
                        .width(.px(self.line_number_width))
                        .pos(.tl(.percent(0), .px(12), .absolute))
                        .children({
                        self.renderErrorGutter();
                    });
                    // Layer 3: Transparent textarea overlay
                    Row()
                        .background(.transparent)
                        .width(.percent(100))
                        .padding(.horizontal(12))
                        .pos(.tl(.percent(0), .percent(0), .absolute)).children({
                        TextArea()
                            .onMount(onMount, .{self})
                            .ref(&self.text_area)
                            .ariaLabel("SQL")
                            // Code, not prose: no spelling marks, capitals or
                            // corrections from the browser or the keyboard.
                            .attribute("spellcheck", "false")
                            .attribute("autocapitalize", "off")
                            .attribute("autocomplete", "off")
                            .attribute("autocorrect", "off")
                            .background(.transparent)
                            .val(&self.text)
                            .width(.percent(100))
                            .scroll(.none())
                            .outline(.none, null)
                            .border(.thin(.transparent))
                            .resize(.none)
                            .textDecoration(.none)
                            .whiteSpace(.pre)
                            .padding(.{ .top = 11, .left = 47 })
                            .fontFamily("DM Mono, monospace")
                            .caret(.{ .type = .line, .color = .hex("#00AAFF") })
                            .fontSize(fontSize())
                            .fontWeight(400)
                            .textColor(.transparent)
                            .onEvent(.input, onChange, .{self})
                            .onEvent(.keydown, onKeyDown, .{self})
                            .onEvent(.keyup, onKeyUp, .{self})
                            .end();
                    });
                });
                // Layer 4: Autocomplete dropdown
                self.autocomplete.render();
            });
        });
        Vapor.Row()
            .width(.percent(100))
            .layout(.center)
            .pos(.bl(.px(-18), .px(0), .absolute))
            .createDraggable(&self.drag)
            .children({
            Vapor.Stack()
                .height(.px(36))
                .width(.percent(100))
                .layout(.center)
                .cursor(.grab)
                .children({
                Vapor.Icon(.chevron_up)
                    .textColor(.palette(.background))
                    .fontSize(10)
                    .end();
                Vapor.Spacer(1)
                    .background(.palette(.background))
                    .width(.percent(100))
                    .end();
                Vapor.Spacer(1)
                    .background(.palette(.text_color))
                    .width(.percent(100))
                    .end();
                Vapor.Icon(.chevron_down)
                    .fontSize(10)
                    .end();
            });
        });
    });
}
