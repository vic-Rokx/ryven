const std = @import("std");
const Vapor = @import("vapor");
const Page = Vapor.Page;
const Box = Vapor.Box;
const Text = Vapor.Text;
const Hooks = Vapor.Static.Hooks;
const TextArea = Vapor.TextArea;
const Vaporize = @import("vaporize");
const SQLHighlighter = @import("sql_syntax_highlighter.zig").SQLHighlighter;
const CoalescedSpan = @import("sql_syntax_highlighter.zig").CoalescedSpan;
const TokenType = @import("sql_syntax_highlighter.zig").TokenType;
const SQLAutoComplete = @import("sql_autocomplete.zig").SQLAutoComplete;
const Icon = Vapor.Icon;

var highlighter: SQLHighlighter = undefined;
var autocomplete: SQLAutoComplete = undefined;

var line_height: f32 = 22.5;

var container_height: f32 = 22.5 * 12;

var drag: Vapor.Draggable = .{ .on_drag = onDrag };

var buffer: [8192]u8 = undefined;
pub var text: []const u8 = "";
pub var on_change: ?*const fn (evt: *Vapor.Event) void = null;
var arena: std.heap.ArenaAllocator = undefined;

// Auto-closing bracket/quote pairs
const AutoClosePair = struct {
    open: u8,
    close: u8,
};

const auto_close_pairs = [_]AutoClosePair{
    .{ .open = '(', .close = ')' },
    .{ .open = '[', .close = ']' },
    .{ .open = '\'', .close = '\'' },
    .{ .open = '"', .close = '"' },
};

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

pub fn init() void {
    arena = std.heap.ArenaAllocator.init(std.heap.wasm_allocator);
    highlighter = SQLHighlighter.init(arena.allocator());
    highlighter.parse(text) catch unreachable;
    highlighter.validateSQL() catch unreachable;

    // Initialize autocomplete
    autocomplete = SQLAutoComplete.init(arena.allocator());
    text = std.fmt.bufPrint(&buffer, "{s}", .{text}) catch unreachable;
}

var text_area: Vapor.Binded = .{};

var last_time: i64 = 0;
pub fn throttle(delay: i64) bool {
    const current_time = std.time.milliTimestamp();
    if (current_time - last_time < delay) {
        return true;
    }
    last_time = current_time;
    return false;
}

fn onChange(evt: *Vapor.Event) void {
    if (throttle(60)) return;
    text = evt.text();
    parse();

    // Autocomplete is triggered from onKeyDown only for word-character keys

    if (on_change) |callback| {
        callback(evt);
    }
}

pub fn parse() void {
    highlighter.recompile(text) catch unreachable;
    highlighter.validateSQL() catch unreachable;
}

var indent_buffer: [8192]u8 = undefined;
var holding_meta: bool = false;
var holding_ctrl: bool = false;
var holding_shift: bool = false;

fn onKeyDown(evt: *Vapor.Event) void {
    const key = evt.key();

    // Handle autocomplete navigation first (when visible)
    if (autocomplete.visible) {
        if (std.mem.eql(u8, key, "ArrowUp")) {
            evt.preventDefault();
            autocomplete.moveUp();
            return;
        } else if (std.mem.eql(u8, key, "ArrowDown")) {
            evt.preventDefault();
            autocomplete.moveDown();
            return;
        } else if (std.mem.eql(u8, key, "Tab") or std.mem.eql(u8, key, "Enter")) {
            if (autocomplete.getSelected()) |_| {
                evt.preventDefault();
                acceptAutocompleteSuggestion();
                return;
            }
        } else if (std.mem.eql(u8, key, "Escape")) {
            evt.preventDefault();
            autocomplete.hide();
            return;
        }
    }

    // Regular key handling
    if (std.mem.eql(u8, key, "Enter")) {
        evt.preventDefault();
        autocomplete.hide();
        handleEnter();
    } else if (std.mem.eql(u8, key, "Tab")) {
        evt.preventDefault();
        handleTab(evt.shiftKey());
    } else if (std.mem.eql(u8, key, "Meta")) {
        holding_meta = true;
    } else if (std.mem.eql(u8, key, "Control")) {
        holding_ctrl = true;
    } else if (std.mem.eql(u8, key, " ") and holding_ctrl) {
        evt.preventDefault();
        triggerAutocomplete();
    } else if (std.mem.eql(u8, key, "Shift")) {
        holding_shift = true;

        // Cmd+Shift+/ → block comment (wraps selection in /* */), Cmd+/ → line comment
    } else if ((std.mem.eql(u8, key, "/") or std.mem.eql(u8, key, "?")) and holding_meta and holding_shift) {
        // evt.preventDefault();
        toggleBlockComment(evt);
    } else if ((std.mem.eql(u8, key, "/") or std.mem.eql(u8, key, "?")) and holding_meta) {
        // evt.preventDefault();
        toggleBlockComment(evt);
    } else if (std.mem.eql(u8, key, "z") and holding_meta and holding_shift) {
        // Redo
    } else if (std.mem.eql(u8, key, "z") and holding_meta) {
        // Undo
    } else if (std.mem.eql(u8, key, "d") and holding_meta) {
        evt.preventDefault();
        duplicateLine();
    } else if (std.mem.eql(u8, key, "k") and holding_meta) {
        evt.preventDefault();
        deleteLine();
    } else if (std.mem.eql(u8, key, "ArrowUp") and holding_meta and evt.altKey()) {
        evt.preventDefault();
        moveLineUp();
    } else if (std.mem.eql(u8, key, "ArrowDown") and holding_meta and evt.altKey()) {
        evt.preventDefault();
        moveLineDown();

        // Auto-closing brackets and quotes: ( [ ' "
    } else if (key.len == 1 and getClosingChar(key[0]) != null) {
        evt.preventDefault();
        const open = key[0];
        const close = getClosingChar(open).?;
        insertAutoClosePair(open, close);

        // Skip over closing chars ) ] if already present at cursor
    } else if (key.len == 1 and isClosingChar(key[0]) and key[0] != '\'' and key[0] != '"') {
        if (trySkipClosingChar(key[0])) {
            evt.preventDefault();
            return;
        }

        // Backspace: delete matching empty pairs like (), [], '', ""
    } else if (std.mem.eql(u8, key, "Backspace")) {
        if (tryDeletePair()) {
            evt.preventDefault();
            autocomplete.hide();
            return;
        }
        autocomplete.hide();
    } else if (std.mem.eql(u8, key, "Delete")) {
        autocomplete.hide();
    } else if (std.mem.eql(u8, key, " ") and !holding_ctrl) {
        autocomplete.hide();
    } else if (std.mem.eql(u8, key, "Escape")) {
        autocomplete.hide();
    } else if (key.len == 1 and (std.ascii.isAlphanumeric(key[0]) or key[0] == '_')) {
        // Only trigger autocomplete when typing word characters
        Vapor.onEnd(triggerAutocompleteLazy);
    } else {
        autocomplete.hide();
    }
}

fn onKeyUp(evt: *Vapor.Event) void {
    const key = evt.key();
    if (std.mem.eql(u8, key, "Meta")) {
        holding_meta = false;
    } else if (std.mem.eql(u8, key, "Control")) {
        holding_ctrl = false;
    } else if (std.mem.eql(u8, key, "Shift")) {
        holding_shift = false;
    }
}

// ============================================================================
// Hover / Token Hit-Testing System (Option 2)
// ============================================================================
// The textarea sits on top and eats all pointer events.
// Instead of trying to hover DOM nodes, we:
//   1. Listen for mousemove on the textarea
//   2. Convert (mouseX, mouseY) → (line, column) using char_width / line_height
//   3. Look up the token at that position from coalesced_lines
//   4. Render a tooltip as an absolutely positioned overlay (same pattern as chart)

const char_width: f32 = 8.7; // Approximate monospace character width
const line_number_width: f32 = 36; // Line number gutter width (24px number + 12px padding)
const editor_padding_top: f32 = 12;
const editor_padding_left: f32 = 12;

// Hover state
var hover_tooltip: HoverTooltip = .{};
var editor_container: Vapor.Binded = .{};

const HoverTooltip = struct {
    visible: bool = false,
    binded: Vapor.Binded = .{},
    x: f32 = 0,
    y: f32 = 0,
    // What we're hovering
    token_text: []const u8 = "",
    token_type: TokenType = .identifier,
    // Error info (if hovering an error)
    error_message: ?[]const u8 = null,
    // Extra info
    detail: ?[]const u8 = null,
};

/// Called on pointermove over the textarea
fn onPointerMove(evt: *Vapor.Event) void {
    // Throttle to ~60fps
    if (throttle(16)) return;

    // Get mouse position relative to the editor container
    const container_rect = editor_container.getBoundingClientRect() orelse return;
    const mouse_x = evt.pageX() - container_rect.left;
    const mouse_y = evt.pageY() - container_rect.top;

    // Account for scroll position
    const scroll_top: f32 = @floatFromInt(text_area.scrollTop());

    // Convert mouse position to line/column
    // Layout: [12px padding][line numbers 24px][12px gap][code...]
    const code_area_left = editor_padding_left + line_number_width;

    // Check if mouse is over the code area (not the line numbers)
    if (mouse_x < code_area_left) {
        hideHoverTooltip();
        return;
    }

    const code_x = mouse_x - code_area_left;
    const code_y = mouse_y + scroll_top - editor_padding_top;

    // Calculate line and column
    const line_idx: usize = @intFromFloat(@max(0, @floor(code_y / line_height)));
    const col_idx: usize = @intFromFloat(@max(0, @floor(code_x / char_width)));

    // Look up the token at this position
    const result = findTokenAtPosition(line_idx, col_idx);

    if (result) |hit| {
        // Update tooltip content
        hover_tooltip.token_text = hit.span.text;
        hover_tooltip.token_type = hit.span.token_type;
        hover_tooltip.error_message = if (hit.span.has_error) getErrorAtLine(hit.line, hit.col) else null;
        hover_tooltip.detail = getTokenDetail(hit.span);

        // Only show tooltip for interesting tokens (errors, keywords, functions, etc.)
        // Don't show for plain identifiers unless they have errors
        if (hit.span.has_error or shouldShowHover(hit.span)) {
            hover_tooltip.visible = true;
            hover_tooltip.x = mouse_x;
            hover_tooltip.y = mouse_y;

            // Position tooltip using translate3d (same as chart tooltip)
            _ = hover_tooltip.binded.translate3d(.{ .x = mouse_x + 12, .y = mouse_y - 40 });
            hover_tooltip.binded.mutateStyleString("display", "block");
            Vapor.cycle();
        } else {
            hideHoverTooltip();
        }
    } else {
        hideHoverTooltip();
    }
}

fn onPointerLeave(_: *Vapor.Event) void {
    hideHoverTooltip();
}

fn hideHoverTooltip() void {
    if (hover_tooltip.visible) {
        hover_tooltip.visible = false;
        hover_tooltip.binded.mutateStyleString("display", "none");
    }
}

// ============================================================================
// Token Hit-Testing
// ============================================================================

const TokenHit = struct {
    span: CoalescedSpan,
    line: usize,
    col: usize,
};

/// Find which token (coalesced span) is at a given (line, column) position
fn findTokenAtPosition(line_idx: usize, col_idx: usize) ?TokenHit {
    const coalesced = highlighter.coalesced_lines orelse return null;

    if (line_idx >= coalesced.len) return null;

    const line_spans = coalesced[line_idx];

    // Walk through spans on this line, tracking column offset
    var current_col: usize = 0;

    for (line_spans) |span| {
        const span_len = span.text.len;
        const span_end = current_col + span_len;

        if (col_idx >= current_col and col_idx < span_end) {
            return TokenHit{
                .span = span,
                .line = line_idx,
                .col = current_col,
            };
        }

        current_col = span_end;
    }

    return null;
}

/// Look up error message at a given line
fn getErrorAtLine(line_idx: usize, _: usize) ?[]const u8 {
    // The highlighter stores errors keyed by (line + column)
    // We need to scan errors for matching line
    var itr = highlighter.errors.iterator();
    while (itr.next()) |entry| {
        const err = entry.value_ptr;
        if (err.line == line_idx + 1) { // lines are 1-indexed in the tokenizer
            return err.message;
        }
    }
    return null;
}

/// Decide if a span is "interesting" enough to show a hover tooltip
fn shouldShowHover(span: CoalescedSpan) bool {
    return switch (span.token_type) {
        .keyword, .clause_keyword => true,
        .function => true,
        .data_type => true,
        .parameter => true,
        .string => false, // strings are self-explanatory
        .number => false,
        .comment => false,
        .operator, .punctuation, .star => false,
        .identifier => false, // plain identifiers — no tooltip unless error
        .whitespace, .newline => false,
    };
}

/// Get a human-readable detail string for a token type
fn getTokenDetail(span: CoalescedSpan) ?[]const u8 {
    return switch (span.token_type) {
        .keyword, .clause_keyword => "SQL Keyword",
        .function => "SQL Function",
        .data_type => "Data Type",
        .parameter => "Parameter",
        .string => "String Literal",
        .number => "Numeric Literal",
        .comment => "Comment",
        .operator => "Operator",
        .punctuation => "Punctuation",
        .star => "Wildcard",
        .identifier => "Identifier",
        .whitespace, .newline => null,
    };
}

// ============================================================================
// Autocomplete Functions
// ============================================================================

fn triggerAutocomplete() void {
    const cursor_pos = text_area.cursorPosition();
    updateAutocompletePosition(cursor_pos);
    autocomplete.show(text, cursor_pos, autocomplete.cursor_x, autocomplete.cursor_y);
}

fn triggerAutocompleteLazy() void {
    const cursor_pos = text_area.cursorPosition();
    updateAutocompletePosition(cursor_pos);
    if (autocomplete.partial_word.len < 1) {
        autocomplete.hide();
    }
}

fn updateAutocompletePosition(cursor_pos: usize) void {
    const text_before_cursor = text[0..cursor_pos];

    var line_count: usize = 1;
    var last_newline: usize = 0;
    for (text_before_cursor, 0..) |c, i| {
        if (c == '\n') {
            line_count += 1;
            last_newline = i + 1;
        }
    }

    const column = cursor_pos - last_newline;

    const cursor_x: f32 = @as(f32, @floatFromInt(column)) * char_width + 48;
    const cursor_y: f32 = @as(f32, @floatFromInt(line_count - 1)) * line_height + 12;

    autocomplete.update(text, cursor_pos, cursor_x, cursor_y);
}

fn acceptAutocompleteSuggestion() void {
    const insert_text = autocomplete.getInsertText() orelse return;
    const partial_start = autocomplete.getPartialStart();
    const cursor_pos = text_area.cursorPosition();

    const before = text[0..partial_start];
    const after = text[cursor_pos..];

    const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{ before, insert_text, after }) catch unreachable;
    text = std.fmt.bufPrint(&buffer, "{s}", .{total}) catch unreachable;

    new_cursor_pos = partial_start + insert_text.len;

    const selected = autocomplete.getSelected();
    if (selected) |s| {
        if (s.kind == .function) {
            const with_parens = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}(){s}", .{ before, insert_text, after }) catch unreachable;
            text = std.fmt.bufPrint(&buffer, "{s}", .{with_parens}) catch unreachable;
            new_cursor_pos = partial_start + insert_text.len + 1;
        }
    }

    autocomplete.hide();
    parse();
    Vapor.onEnd(updateCursorPosition);
}

// ============================================================================
// Editor Functions
// ============================================================================

fn toggleSQLComment(_: *Vapor.Event) void {
    const cursor_pos = text_area.cursorPosition();
    const line_bounds = getLineBounds(cursor_pos);
    const line = text[line_bounds.start..line_bounds.end];

    var content_start: usize = 0;
    for (line) |c| {
        if (c == ' ' or c == '\t') {
            content_start += 1;
        } else {
            break;
        }
    }

    const content = line[content_start..];
    var result: []const u8 = undefined;

    if (std.mem.startsWith(u8, content, "-- ")) {
        result = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}", .{ line[0..content_start], content[3..] }) catch unreachable;
        new_cursor_pos = if (cursor_pos >= 3) cursor_pos - 3 else cursor_pos;
    } else if (std.mem.startsWith(u8, content, "--")) {
        result = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}", .{ line[0..content_start], content[2..] }) catch unreachable;
        new_cursor_pos = if (cursor_pos >= 2) cursor_pos - 2 else cursor_pos;
    } else {
        result = std.fmt.allocPrint(Vapor.arena(.frame), "{s}-- {s}", .{ line[0..content_start], content }) catch unreachable;
        new_cursor_pos = cursor_pos + 3;
    }

    // const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{ text[0..line_bounds.start], result, text[line_bounds.end..] }) catch unreachable;
    // text = std.fmt.bufPrint(&buffer, "{s}", .{total}) catch unreachable;

    replaceText(line_bounds.start, line_bounds.end, result);
    parse();

    // if (on_change) |callback| {
    //     callback(evt);
    // }

    Vapor.onEnd(updateCursorPosition);
}

/// Toggle line comments (--) on each line in the selection.
/// If all selected lines are already commented, uncomment them.
/// Otherwise, comment all lines.
fn toggleBlockComment(evt: *Vapor.Event) void {
    const selection = text_area.selection() orelse return;
    if (selection.start == selection.end) {
        toggleSQLComment(evt);
        return;
    }

    // Expand selection to full lines
    const line_start = if (std.mem.lastIndexOf(u8, text[0..selection.start], "\n")) |pos| pos + 1 else 0;
    const line_end = if (std.mem.indexOfPos(u8, text, selection.end, "\n")) |pos| pos else text.len;

    const selected_block = text[line_start..line_end];

    // Check if ALL non-empty lines are already commented
    var all_commented = true;
    var line_iter = std.mem.splitSequence(u8, selected_block, "\n");
    while (line_iter.next()) |line| {
        const trimmed = std.mem.trimLeft(u8, line, " \t");
        if (trimmed.len > 0 and !std.mem.startsWith(u8, trimmed, "--")) {
            all_commented = false;
            break;
        }
    }

    // Build result
    var result = std.array_list.Managed(u8).init(Vapor.arena(.frame));
    var iter = std.mem.splitSequence(u8, selected_block, "\n");
    var first = true;

    while (iter.next()) |line| {
        if (!first) result.append('\n') catch unreachable;
        first = false;

        if (all_commented) {
            // Uncomment: strip leading "-- " or "--"
            var content_start: usize = 0;
            for (line) |c| {
                if (c == ' ' or c == '\t') {
                    content_start += 1;
                } else break;
            }
            const content = line[content_start..];
            if (std.mem.startsWith(u8, content, "-- ")) {
                result.appendSlice(line[0..content_start]) catch unreachable;
                result.appendSlice(content[3..]) catch unreachable;
            } else if (std.mem.startsWith(u8, content, "--")) {
                result.appendSlice(line[0..content_start]) catch unreachable;
                result.appendSlice(content[2..]) catch unreachable;
            } else {
                result.appendSlice(line) catch unreachable;
            }
        } else {
            // Comment: prepend "-- " after existing indentation
            if (line.len == 0) {
                // Keep empty lines empty
                continue;
            }
            var content_start: usize = 0;
            for (line) |c| {
                if (c == ' ' or c == '\t') {
                    content_start += 1;
                } else break;
            }
            result.appendSlice(line[0..content_start]) catch unreachable;
            result.appendSlice("-- ") catch unreachable;
            result.appendSlice(line[content_start..]) catch unreachable;
        }
    }

    // const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{ text[0..line_start], result.items, text[line_end..] }) catch unreachable;
    // text = std.fmt.bufPrint(&buffer, "{s}", .{total}) catch unreachable;

    replaceText(line_start, line_end, result.items);

    // Keep cursor roughly in place
    new_cursor_pos = line_start + result.items.len;
    parse();

    // if (on_change) |callback| {
    //     callback(evt);
    // }

    Vapor.onEnd(updateCursorPosition);
}
/// Insert an auto-closing pair: open + close, cursor between them.
/// If there's a selection, wrap it: open + selection + close.
fn insertAutoClosePair(open: u8, close: u8) void {
    const cursor_pos = text_area.cursorPosition();
    const selection = text_area.selection() orelse return;

    if (selection.start != selection.end) {
        // Wrap selection in the pair
        const selected = text[selection.start..selection.end];
        const wrapped = std.fmt.allocPrint(Vapor.arena(.frame), "{c}{s}{c}", .{ open, selected, close }) catch unreachable;
        const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{ text[0..selection.start], wrapped, text[selection.end..] }) catch unreachable;
        text = std.fmt.bufPrint(&buffer, "{s}", .{total}) catch unreachable;
        new_cursor_pos = selection.start + wrapped.len;
    } else {
        // For quotes: if next char is the same quote, just skip over it
        if (open == close and cursor_pos < text.len and text[cursor_pos] == close) {
            new_cursor_pos = cursor_pos + 1;
            Vapor.onEnd(updateCursorPosition);
            return;
        }

        // Insert pair, place cursor between them
        const pair = std.fmt.allocPrint(Vapor.arena(.frame), "{c}{c}", .{ open, close }) catch unreachable;
        const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{ text[0..cursor_pos], pair, text[cursor_pos..] }) catch unreachable;
        text = std.fmt.bufPrint(&buffer, "{s}", .{total}) catch unreachable;
        new_cursor_pos = cursor_pos + 1; // Between the pair
    }

    parse();
    Vapor.onEnd(updateCursorPosition);
}

/// When typing a closing char (like ')') and the next char is already that
/// closing char, skip over it instead of inserting a duplicate.
fn trySkipClosingChar(close: u8) bool {
    const cursor_pos = text_area.cursorPosition();
    if (cursor_pos < text.len and text[cursor_pos] == close) {
        new_cursor_pos = cursor_pos + 1;
        Vapor.onEnd(updateCursorPosition);
        return true;
    }
    return false;
}

/// On backspace, if cursor is between a matching pair like (), [], '', "",
/// delete both characters at once.
fn tryDeletePair() bool {
    const cursor_pos = text_area.cursorPosition();
    if (cursor_pos == 0 or cursor_pos >= text.len) return false;

    const before = text[cursor_pos - 1];
    const after = text[cursor_pos];

    for (auto_close_pairs) |pair| {
        if (before == pair.open and after == pair.close) {
            const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}", .{ text[0 .. cursor_pos - 1], text[cursor_pos + 1 ..] }) catch unreachable;
            text = std.fmt.bufPrint(&buffer, "{s}", .{total}) catch unreachable;
            new_cursor_pos = cursor_pos - 1;
            parse();
            Vapor.onEnd(updateCursorPosition);
            return true;
        }
    }
    return false;
}

fn handleEnter() void {
    const cursor_pos = text_area.cursorPosition();

    const line_start = std.mem.lastIndexOf(u8, text[0..cursor_pos], "\n") orelse 0;
    const actual_line_start = if (line_start == 0) 0 else line_start + 1;

    const current_line = text[actual_line_start..cursor_pos];

    var indent_count: usize = 0;
    for (current_line) |c| {
        if (c == ' ' or c == '\t') {
            indent_count += 1;
        } else {
            break;
        }
    }

    var extra_indent: usize = 0;

    const trimmed = std.mem.trim(u8, current_line, " \t");
    const trimmed_upper = blk: {
        var upper_buf: [256]u8 = undefined;
        const len = @min(trimmed.len, 256);
        for (trimmed[0..len], 0..) |c, i| {
            upper_buf[i] = std.ascii.toUpper(c);
        }
        break :blk upper_buf[0..len];
    };

    if (std.mem.endsWith(u8, trimmed_upper, "BEGIN") or
        std.mem.endsWith(u8, trimmed_upper, "CASE") or
        std.mem.endsWith(u8, trimmed_upper, "THEN") or
        std.mem.endsWith(u8, trimmed_upper, "ELSE") or
        std.mem.endsWith(u8, trimmed_upper, "(") or
        std.mem.endsWith(u8, trimmed_upper, "AS ("))
    {
        extra_indent = 2;
    }

    const total_indent = indent_count + extra_indent;
    @memset(indent_buffer[0..total_indent], ' ');

    const insert = std.fmt.allocPrint(Vapor.arena(.frame), "\n{s}", .{indent_buffer[0..total_indent]}) catch unreachable;
    new_cursor_pos = cursor_pos + insert.len;

    const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}{s}", .{ text[0..actual_line_start], current_line, insert, text[cursor_pos..] }) catch unreachable;

    text = std.fmt.bufPrint(&buffer, "{s}", .{total}) catch unreachable;
    parse();
    Vapor.onEnd(updateCursorPosition);
}

fn handleTab(shift: bool) void {
    const cursor_pos = text_area.cursorPosition();
    const selection = text_area.selection() orelse return;

    if (selection.start != selection.end) {
        if (shift) {
            handleOutdent(selection.start, selection.end);
        } else {
            handleIndent(selection.start, selection.end);
        }
    } else {
        if (shift) {
            outdentCurrentLine();
        } else {
            const indent = "  ";
            const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{ text[0..cursor_pos], indent, text[cursor_pos..] }) catch unreachable;
            text = std.fmt.bufPrint(&buffer, "{s}", .{total}) catch unreachable;
            new_cursor_pos = cursor_pos + indent.len;
            parse();
            Vapor.onEnd(updateCursorPosition);
        }
    }
}

fn handleIndent(start: usize, end: usize) void {
    const line_start = if (std.mem.lastIndexOf(u8, text[0..start], "\n")) |pos| pos + 1 else 0;
    const line_end = std.mem.indexOf(u8, text[end..], "\n") orelse text.len;
    const actual_end = end + line_end;

    var result = std.array_list.Managed(u8).init(Vapor.arena(.frame));
    var line_iter = std.mem.splitSequence(u8, text[line_start..actual_end], "\n");
    var first = true;

    while (line_iter.next()) |line| {
        if (!first) result.append('\n') catch unreachable;
        first = false;
        if (line.len > 0) {
            result.appendSlice("  ") catch unreachable;
        }
        result.appendSlice(line) catch unreachable;
    }

    const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{ text[0..line_start], result.items, text[actual_end..] }) catch unreachable;
    text = std.fmt.bufPrint(&buffer, "{s}", .{total}) catch unreachable;
    new_cursor_pos = start + 2;
    parse();
    Vapor.onEnd(updateCursorPosition);
}

fn handleOutdent(start: usize, end: usize) void {
    const line_start = if (std.mem.lastIndexOf(u8, text[0..start], "\n")) |pos| pos + 1 else 0;
    const line_end = std.mem.indexOf(u8, text[end..], "\n") orelse text.len;
    const actual_end = end + line_end;

    var result = std.array_list.Managed(u8).init(Vapor.arena(.frame));
    var line_iter = std.mem.splitSequence(u8, text[line_start..actual_end], "\n");
    var first = true;

    while (line_iter.next()) |line| {
        if (!first) result.append('\n') catch unreachable;
        first = false;

        var skip: usize = 0;
        if (line.len > 0 and line[0] == ' ') {
            skip = 1;
            if (line.len > 1 and line[1] == ' ') {
                skip = 2;
            }
        }
        result.appendSlice(line[skip..]) catch unreachable;
    }

    const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{ text[0..line_start], result.items, text[actual_end..] }) catch unreachable;
    text = std.fmt.bufPrint(&buffer, "{s}", .{total}) catch unreachable;
    new_cursor_pos = if (start >= 2) start - 2 else start;
    parse();
    Vapor.onEnd(updateCursorPosition);
}

fn outdentCurrentLine() void {
    const cursor_pos = text_area.cursorPosition();
    const line_bounds = getLineBounds(cursor_pos);
    const line = text[line_bounds.start..line_bounds.end];

    var skip: usize = 0;
    if (line.len > 0 and line[0] == ' ') {
        skip = 1;
        if (line.len > 1 and line[1] == ' ') {
            skip = 2;
        }
    }

    const outdented = line[skip..];
    const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{ text[0..line_bounds.start], outdented, text[line_bounds.end..] }) catch unreachable;

    text = std.fmt.bufPrint(&buffer, "{s}", .{total}) catch unreachable;
    new_cursor_pos = if (cursor_pos >= skip) cursor_pos - skip else cursor_pos;
    parse();
    Vapor.onEnd(updateCursorPosition);
}

const LineBounds = struct {
    start: usize,
    end: usize,
};

fn getLineBounds(cursor_pos: usize) LineBounds {
    const line_start = if (std.mem.lastIndexOf(u8, text[0..cursor_pos], "\n")) |pos| pos + 1 else 0;
    const line_end = std.mem.indexOfPos(u8, text, cursor_pos, "\n") orelse text.len;
    return .{ .start = line_start, .end = line_end };
}

fn moveLineUp() void {
    const cursor_pos = text_area.cursorPosition();
    const line_bounds = getLineBounds(cursor_pos);

    if (line_bounds.start == 0) return;

    const prev_line_end = line_bounds.start - 1;
    const prev_line_start = if (std.mem.lastIndexOf(u8, text[0..prev_line_end], "\n")) |pos| pos + 1 else 0;

    const current_line = text[line_bounds.start..line_bounds.end];
    const prev_line = text[prev_line_start..prev_line_end];

    const swapped = std.fmt.allocPrint(Vapor.arena(.frame), "{s}\n{s}", .{ current_line, prev_line }) catch unreachable;
    const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{ text[0..prev_line_start], swapped, text[line_bounds.end..] }) catch unreachable;

    text = std.fmt.bufPrint(&buffer, "{s}", .{total}) catch unreachable;
    new_cursor_pos = prev_line_start + (cursor_pos - line_bounds.start);
    parse();
    Vapor.onEnd(updateCursorPosition);
}

fn moveLineDown() void {
    const cursor_pos = text_area.cursorPosition();
    const line_bounds = getLineBounds(cursor_pos);

    if (line_bounds.end >= text.len) return;

    const next_line_start = line_bounds.end + 1;
    const next_line_end = std.mem.indexOfPos(u8, text, next_line_start, "\n") orelse text.len;

    const current_line = text[line_bounds.start..line_bounds.end];
    const next_line = text[next_line_start..next_line_end];

    const swapped = std.fmt.allocPrint(Vapor.arena(.frame), "{s}\n{s}", .{ next_line, current_line }) catch unreachable;
    const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{ text[0..line_bounds.start], swapped, text[next_line_end..] }) catch unreachable;

    text = std.fmt.bufPrint(&buffer, "{s}", .{total}) catch unreachable;
    new_cursor_pos = next_line_start + next_line.len + 1 + (cursor_pos - line_bounds.start);
    parse();
    Vapor.onEnd(updateCursorPosition);
}

fn duplicateLine() void {
    const cursor_pos = text_area.cursorPosition();
    const line_bounds = getLineBounds(cursor_pos);
    const line = text[line_bounds.start..line_bounds.end];

    const duplicated = std.fmt.allocPrint(Vapor.arena(.frame), "{s}\n{s}", .{ line, line }) catch unreachable;
    const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}{s}", .{ text[0..line_bounds.start], duplicated, text[line_bounds.end..] }) catch unreachable;

    text = std.fmt.bufPrint(&buffer, "{s}", .{total}) catch unreachable;
    new_cursor_pos = line_bounds.end + 1 + (cursor_pos - line_bounds.start);
    parse();
    Vapor.onEnd(updateCursorPosition);
}

fn deleteLine() void {
    const cursor_pos = text_area.cursorPosition();
    const line_bounds = getLineBounds(cursor_pos);

    const delete_end = if (line_bounds.end < text.len) line_bounds.end + 1 else line_bounds.end;

    const total = std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}", .{ text[0..line_bounds.start], text[delete_end..] }) catch unreachable;
    text = std.fmt.bufPrint(&buffer, "{s}", .{total}) catch unreachable;
    new_cursor_pos = line_bounds.start;
    parse();
    Vapor.onEnd(updateCursorPosition);
}

var new_cursor_pos: usize = 0;
fn updateCursorPosition() void {
    text_area.setCursorPosition(new_cursor_pos);

    const cursor_pos = new_cursor_pos;
    std.log.info("cursor_pos {d} {d}", .{ text.len, cursor_pos });
    const text_before_cursor = text[0..cursor_pos];

    var line_count: usize = 1;
    for (text_before_cursor) |c| {
        if (c == '\n') line_count += 1;
    }

    const cursor_top = @as(f32, @floatFromInt(line_count - 1)) * line_height;
    const current_scroll: f32 = @floatFromInt(text_area.scrollTop());
    const viewport_height: f32 = container_height - 48;

    const padding = line_height * 2;

    if (cursor_top > current_scroll + viewport_height - padding) {
        const new_scroll = cursor_top + padding - viewport_height;
        text_area.scrollToTop(@intFromFloat(new_scroll));
    } else if (cursor_top < current_scroll + padding) {
        const new_scroll = @max(0, cursor_top - padding);
        text_area.scrollToTop(@intFromFloat(new_scroll));
    }
}

/// Replace a range of text through the browser's editing API (undo-aware)
fn replaceText(start: usize, end: usize, replacement: []const u8) void {
    text_area.replaceRange(start, end, replacement);
    // text gets updated via onChange -> evt.text()
    parse();
}

fn onScroll(_: *Vapor.Event) void {
    if (throttle(8)) return;
    const scroll_top = text_area.scrollTop();
    binded_highlighter.scrollToTop(scroll_top);
    // Hide hover tooltip on scroll since positions shift
    hideHoverTooltip();
}

var binded_highlighter: Vapor.Binded = .{};

var copied: bool = false;
fn copy() void {
    Vapor.Clipboard.copy(text);
    copied = true;
    Vapor.registerCtxTimeout("sql_editor_copy", 1000, toggleIcon, .{{}});
}

fn toggleIcon(_: void) void {
    copied = false;
}

var size: f32 = 128 + 256;
fn onDrag(draggable: *Vapor.Draggable, _: *Vapor.Event) void {
    size += draggable.movement_y;
    container.mutateAttribute(.{ .height = .{ .value = size, .unit = .px } });
}

// ============================================================================
// Render
// ============================================================================

var container: Vapor.Binded = .{};
pub fn render() void {
    Vapor.Stack()
        .height(.px(size))
        .width(.percent(100))
        .pos(.relative)
        .ref(&container)
        .children({
        // Header bar
        Box()
            .width(.percent(100))
            .padding(.horizontal(12))
            .height(.px(48))
            .background(.hex("#1e1e1e"))
            .layout(.x_between_center)
            .children({
            Box().layout(.left_center).spacing(12).children({
                Text("SQL")
                    .font(16, 600, .white)
                    .end();

                Text("Ctrl+Space: autocomplete")
                    .font(11, 400, .hex("#666666"))
                    .end();
            });
            Vapor.Button(copy)
                .cursor(.pointer)
                .background(.transparent)
                .size(.square_px(24))
                .children({
                if (copied) {
                    Icon(.check)
                        .font(16, 400, .palette(.background))
                        .end();
                } else {
                    Icon(.clipboard)
                        .font(16, 400, .palette(.background))
                        .end();
                }
            });
        });

        // Editor area with hover tooltip overlay
        Box()
            .ref(&editor_container)
            .height(.grow)
            .width(.percent(100))
            .pos(.relative)
            .layout(.center)
            .spacing(16)
            .background(.hex("#282828"))
            .children({
            // Layer 1: Syntax highlighted background
            Box()
                .ref(&binded_highlighter)
                .height(.percent(100))
                .width(.percent(100))
                .padding(.horizontal(12))
                .scroll(.scroll_y())
                .pos(.tl(.percent(0), .percent(0), .absolute)).children({
                highlighter.render() catch unreachable;
            });

            // Layer 2: Transparent textarea overlay (captures all input + pointer events)
            Box()
                .background(.transparent)
                .width(.percent(100))
                .height(.percent(100))
                .padding(.horizontal(12))
                .pos(.tl(.percent(0), .percent(0), .absolute)).children({
                TextArea()
                    .ref(&text_area)
                    .background(.transparent)
                    .val(&text)
                    .placeholder(text)
                    .width(.percent(100))
                    .outline(.none)
                    .border(.none)
                    .resize(.none)
                    .border(.simple(.transparent))
                    .height(.percent(100))
                    .whitespace(.pre)
                    .padding(.tblr(11, 0, 47, 0))
                    .fontFamily("DM Mono, monospace")
                    .caret(.{ .type = .block, .color = .white })
                    .textDecoration(.none)
                    .font(15, 400, .transparent)
                    .onScroll(onScroll)
                    .onChange(onChange)
                    .onEvent(.keydown, onKeyDown)
                    .onEvent(.keyup, onKeyUp)
                    .onEvent(.pointermove, onPointerMove)
                    .onEvent(.pointerleave, onPointerLeave)
                    .end();
            });

            // Layer 3: Hover tooltip (absolutely positioned, pointer-events: none)
            renderHoverTooltip();

            // Layer 4: Autocomplete dropdown overlay
            autocomplete.render();
        });

        Vapor.Box()
            .width(.percent(100))
            .layout(.center)
            .pos(.bl(.px(-18), .px(0), .absolute))
            .createDraggable(&drag)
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

/// Render the hover tooltip as an absolutely-positioned overlay.
/// Uses the same pattern as the chart tooltip: positioned via translate3d,
/// toggled via display:none/block, pointer-events:none so it doesn't
/// interfere with the textarea.
fn renderHoverTooltip() void {
    Box()
        .ref(&hover_tooltip.binded)
        .pos(.tl(.px(0), .px(0), .absolute))
        .inlineStyle("pointer-events: none; display: none;", .{})
        .duration(80)
        .transition(.{
            .properties = &.{.transform},
            .duration = 80,
            .timing = .ease,
        })
        .zIndex(900)
        .children({
        // Error tooltip (red accent)
        if (hover_tooltip.error_message) |err_msg| {
            Box()
                .padding(.all(8))
                .background(.hex("#1e1e1e"))
                .border(.{ .thickness = .all(1), .color = .hex("#f44747"), .style = .solid })
                .width(.px(320))
                .spacing(8)
                .layout(.left_center)
                .children({
                // Error icon + message
                Box()
                    .layout(.left_center)
                    .spacing(6)
                    .children({
                    Box()
                        .size(.square_px(6))
                        .radius(.all(3))
                        .background(.hex("#f44747"))
                        .children({});
                    Text(err_msg)
                        .font(12, 500, .hex("#f44747"))
                        .end();
                });

                // Token text below error
                if (hover_tooltip.visible) {
                    Box()
                        .children({
                        Text(hover_tooltip.token_text)
                            .fontFamily("DM Mono, monospace")
                            .font(11, 400, .hex("#808080"))
                            .end();
                    });
                }
            });
        } else if (hover_tooltip.visible and hover_tooltip.detail != null) {
            // Info tooltip (normal, for keywords/functions/types)
            Box()
                .padding(.xy(10, 6))
                .background(.hex("#1e1e1e"))
                .border(.{ .thickness = .all(1), .color = .hex("#3d3d3d"), .style = .solid })
                .width(.px(280))
                .spacing(8)
                .layout(.left_center)
                .children({
                // Token text (monospace)
                Box()
                    .layout(.left_center)
                    .children({
                    Text(hover_tooltip.token_text)
                        .fontFamily("DM Mono, monospace")
                        .font(13, 500, tokenTypeColor(hover_tooltip.token_type))
                        .end();
                });

                // Detail label
                if (hover_tooltip.detail) |detail| {
                    Text(detail)
                        .font(11, 400, .hex("#808080"))
                        .end();
                }
            });
        }
    });
}

/// Map token type to the same colors used in the syntax highlighter
fn tokenTypeColor(token_type: TokenType) Vapor.Types.Color {
    return switch (token_type) {
        .keyword, .clause_keyword => .hex("#82AAFF"),
        .function => .hex("#C792EA"),
        .data_type => .hex("#FFCB6B"),
        .string => .hex("#C3E88D"),
        .number => .hex("#F78C6C"),
        .comment => .hex("#546E7A"),
        .parameter => .hex("#89DDFF"),
        .operator, .punctuation, .star => .hex("#89DDFF"),
        .identifier => .hex("#EEFFFF"),
        .whitespace, .newline => .hex("#EEFFFF"),
    };
}
