const std = @import("std");
const Allocator = std.mem.Allocator;
const Vapor = @import("vapor");
const Box = Vapor.Box;
const Text = Vapor.Text;
const List = Vapor.List;
const ListItem = Vapor.ListItem;
const Icon = Vapor.Icon;
const Stack = Vapor.Stack;
const IconTokens = Vapor.IconTokens;

// ============================================================================
// Suggestion Types
// ============================================================================

pub const SuggestionKind = enum {
    keyword,
    clause,
    function,
    data_type,
    operator,
    snippet,
    database,
    schema,
    table,
    column,

    pub fn icon(self: SuggestionKind) Vapor.IconTokens {
        return switch (self) {
            .keyword => .body_text,
            .clause => .list_columns,
            .function => .braces,
            .data_type => .box,
            .operator => .plus_slash_minus,
            .snippet => .code_square,
            .database => .box,
            .schema => .list_columns,
            .table => .list_columns,
            .column => .body_text,
        };
    }

    pub fn color(self: SuggestionKind) Vapor.Types.Color {
        return switch (self) {
            .keyword => .white,
            .clause => .hex("#82AAFF"),
            .function => .hex("#C792EA"),
            .data_type => .hex("#FFCB6B"),
            .operator => .hex("#89DDFF"),
            .snippet => .hex("#C3E88D"),
            .database => .hex("#4EC9B0"),
            .schema => .hex("#DCDCAA"),
            .table => .hex("#569CD6"),
            .column => .hex("#9CDCFE"),
        };
    }
};

pub const Suggestion = struct {
    text: []const u8,
    kind: SuggestionKind,
    detail: ?[]const u8 = null,
    insert_text: ?[]const u8 = null, // For snippets with placeholders
    score: u32 = 0, // For ranking
    binded: Vapor.Element = .{},

    pub fn scrollIntoView(self: *Suggestion) void {
        self.binded.scrollIntoView(.{ .behavior = .instant, .block = .nearest });
    }
};

// ============================================================================
// SQL Context Detection
// ============================================================================

pub const SQLContext = enum {
    initial, // Start of query or after semicolon
    after_select, // Expecting columns
    after_select_column, // After a column, expecting comma or FROM
    after_from, // Expecting table name
    after_table, // After table name, expecting JOIN/WHERE/etc
    after_join, // Expecting table name
    after_on, // Expecting join condition
    after_where, // Expecting condition
    after_group_by, // Expecting columns
    after_order_by, // Expecting columns
    after_having, // Expecting condition
    after_insert, // Expecting INTO
    after_insert_into, // Expecting table name
    after_values, // Expecting values
    after_update, // Expecting table name
    after_set, // Expecting column = value
    after_create, // Expecting TABLE/INDEX/etc
    after_alter, // Expecting TABLE/etc
    after_drop, // Expecting TABLE/etc
    in_function, // Inside function parentheses
    after_dot, // After table.column dot
    after_operator, // After comparison operator
    after_and_or, // After AND/OR
    in_parentheses, // Inside parentheses
    unknown,
};

// ============================================================================
// SQL Autocomplete Engine
// ============================================================================

pub const SQLAutoComplete = struct {
    allocator: Allocator,
    suggestions: std.array_list.Managed(Suggestion),
    filtered: std.array_list.Managed(Suggestion),
    selected_index: usize = 0,
    visible: bool = false,
    partial_word: []const u8 = "",
    partial_start: usize = 0,
    cursor_x: f32 = 0,
    cursor_y: f32 = 0,
    context: SQLContext = .initial,
    max_suggestions: usize = 32,

    custom: std.array_list.Managed(Suggestion) = undefined,

    const Self = @This();

    pub fn init(allocator: Allocator) Self {
        return .{
            .allocator = allocator,
            .suggestions = std.array_list.Managed(Suggestion).init(allocator),
            .filtered = std.array_list.Managed(Suggestion).init(allocator),
            .custom = std.array_list.Managed(Suggestion).init(allocator),
        };
    }

    pub fn deinit(self: *Self) void {
        self.suggestions.deinit();
        self.filtered.deinit();
        self.custom.deinit();
    }

    // ========================================================================
    // Custom Suggestions API
    // ========================================================================

    /// Add a single custom suggestion (e.g. a database, schema, table, or column).
    pub fn addCustomEntry(self: *Self, text: []const u8, kind: SuggestionKind, detail: ?[]const u8) void {
        self.custom.append(.{ .text = text, .kind = kind, .detail = detail, .score = 0 }) catch {};
    }

    /// Add many custom suggestions at once.
    pub fn addCustomEntries(self: *Self, entries: []const Suggestion) void {
        for (entries) |entry| {
            self.custom.append(entry) catch {};
        }
    }

    /// Remove all custom suggestions.
    pub fn clearCustomEntries(self: *Self) void {
        self.custom.clearRetainingCapacity();
    }

    /// Remove only custom suggestions of a specific kind.
    pub fn clearCustomEntriesByKind(self: *Self, kind: SuggestionKind) void {
        var i: usize = 0;
        while (i < self.custom.items.len) {
            if (self.custom.items[i].kind == kind) {
                _ = self.custom.orderedRemove(i);
            } else {
                i += 1;
            }
        }
    }

    fn addCustomByKind(self: *Self, kinds: []const SuggestionKind) void {
        for (self.custom.items) |entry| {
            for (kinds) |kind| {
                if (entry.kind == kind) {
                    self.suggestions.append(entry) catch {};
                    break;
                }
            }
        }
    }

    fn hasCustomKind(self: *Self, kind: SuggestionKind) bool {
        for (self.custom.items) |entry| {
            if (entry.kind == kind) return true;
        }
        return false;
    }

    // ========================================================================
    // Context Detection
    // ========================================================================

    pub fn detectContext(self: *Self, text: []const u8, cursor_pos: usize) SQLContext {
        _ = self;

        if (cursor_pos == 0 or text.len == 0) return .initial;

        // Find tokens before cursor
        var tokens = std.array_list.Managed(TokenInfo).init(std.heap.page_allocator);
        defer tokens.deinit();

        var pos: usize = 0;
        var in_string = false;
        var token_start: usize = 0;

        while (pos < cursor_pos) {
            const c = text[pos];

            if (c == '\'') {
                in_string = !in_string;
                pos += 1;
                continue;
            }

            if (in_string) {
                pos += 1;
                continue;
            }

            if (isWhitespace(c)) {
                if (pos > token_start) {
                    const token_text = text[token_start..pos];
                    if (token_text.len > 0 and !isAllWhitespace(token_text)) {
                        tokens.append(.{ .text = token_text, .pos = token_start }) catch {};
                    }
                }
                token_start = pos + 1;
                pos += 1;
                continue;
            }

            if (isPunctuation(c)) {
                if (pos > token_start) {
                    const token_text = text[token_start..pos];
                    if (token_text.len > 0 and !isAllWhitespace(token_text)) {
                        tokens.append(.{ .text = token_text, .pos = token_start }) catch {};
                    }
                }
                tokens.append(.{ .text = text[pos .. pos + 1], .pos = pos }) catch {};
                token_start = pos + 1;
                pos += 1;
                continue;
            }

            pos += 1;
        }

        // Add final token if any
        if (pos > token_start and token_start < text.len) {
            const final = text[token_start..@min(pos, text.len)];
            if (final.len > 0 and !isAllWhitespace(final)) {
                tokens.append(.{ .text = final, .pos = token_start }) catch {};
            }
        }

        if (tokens.items.len == 0) return .initial;

        // Analyze last few tokens
        const last = tokens.items[tokens.items.len - 1];
        const last_upper = toUpper(last.text);

        // Check for dot (table.column)
        if (std.mem.eql(u8, last.text, ".")) {
            return .after_dot;
        }

        // Check operators
        if (isOperator(last.text)) {
            return .after_operator;
        }

        // Check parentheses
        if (std.mem.eql(u8, last.text, "(")) {
            // Check if previous token was a function
            if (tokens.items.len >= 2) {
                const prev = tokens.items[tokens.items.len - 2];
                if (isFunction(toUpper(prev.text))) {
                    return .in_function;
                }
            }
            return .in_parentheses;
        }

        // Check keywords
        if (std.mem.eql(u8, last_upper, "SELECT")) return .after_select;
        if (std.mem.eql(u8, last_upper, "FROM")) return .after_from;
        if (std.mem.eql(u8, last_upper, "JOIN")) return .after_join;
        if (std.mem.eql(u8, last_upper, "ON")) return .after_on;
        if (std.mem.eql(u8, last_upper, "WHERE")) return .after_where;
        if (std.mem.eql(u8, last_upper, "AND") or std.mem.eql(u8, last_upper, "OR")) return .after_and_or;
        if (std.mem.eql(u8, last_upper, "BY")) {
            // Check if ORDER BY or GROUP BY
            if (tokens.items.len >= 2) {
                const prev = tokens.items[tokens.items.len - 2];
                const prev_upper = toUpper(prev.text);
                if (std.mem.eql(u8, prev_upper, "ORDER")) return .after_order_by;
                if (std.mem.eql(u8, prev_upper, "GROUP")) return .after_group_by;
            }
        }
        if (std.mem.eql(u8, last_upper, "HAVING")) return .after_having;
        if (std.mem.eql(u8, last_upper, "INSERT")) return .after_insert;
        if (std.mem.eql(u8, last_upper, "INTO")) return .after_insert_into;
        if (std.mem.eql(u8, last_upper, "VALUES")) return .after_values;
        if (std.mem.eql(u8, last_upper, "UPDATE")) return .after_update;
        if (std.mem.eql(u8, last_upper, "SET")) return .after_set;
        if (std.mem.eql(u8, last_upper, "CREATE")) return .after_create;
        if (std.mem.eql(u8, last_upper, "ALTER")) return .after_alter;
        if (std.mem.eql(u8, last_upper, "DROP")) return .after_drop;

        // Look back further for context
        var i = tokens.items.len;
        while (i > 0) {
            i -= 1;
            const tok = tokens.items[i];
            const tok_upper = toUpper(tok.text);

            if (std.mem.eql(u8, tok_upper, "SELECT")) {
                // Check if we've passed FROM
                var j = i + 1;
                while (j < tokens.items.len) : (j += 1) {
                    if (std.mem.eql(u8, toUpper(tokens.items[j].text), "FROM")) {
                        return .after_table;
                    }
                }
                return .after_select_column;
            }
            if (std.mem.eql(u8, tok_upper, "FROM") or std.mem.eql(u8, tok_upper, "JOIN")) {
                return .after_table;
            }
            if (std.mem.eql(u8, tok_upper, "WHERE") or std.mem.eql(u8, tok_upper, "ON")) {
                return .after_where;
            }
            if (std.mem.eql(u8, tok.text, ";")) {
                return .initial;
            }
        }

        return .unknown;
    }

    // ========================================================================
    // Suggestion Generation
    // ========================================================================

    pub fn generateSuggestions(self: *Self, text: []const u8, cursor_pos: usize) void {
        self.suggestions.clearRetainingCapacity();
        self.context = self.detectContext(text, cursor_pos);

        // Extract partial word being typed
        self.extractPartialWord(text, cursor_pos);

        // Add context-specific suggestions (these will be prioritized by the filter)
        switch (self.context) {
            .initial => {
                // self.addCustomByKind(&.{ .database, .schema });
            },
            .after_select => {
                self.addSuggestion("*", .operator, "Select all columns");
                self.addSuggestion("DISTINCT", .keyword, "Remove duplicates");
                self.addColumns();
            },
            .after_select_column => {
                self.addSuggestion(",", .operator, "Add another column");
                self.addSuggestion("FROM", .clause, "Specify table");
                self.addSuggestion("AS", .keyword, "Column alias");
            },
            .after_from, .after_join => {
                // self.addTables();
                // self.addCustomByKind(&.{ .database, .schema });
                self.addSuggestion("(", .operator, "Subquery");
            },
            .after_table => {
                self.addClauseKeywords(&.{ "WHERE", "JOIN", "LEFT JOIN", "RIGHT JOIN", "INNER JOIN", "FULL OUTER JOIN", "CROSS JOIN", "ON", "GROUP BY", "ORDER BY", "LIMIT", "OFFSET", "UNION", "HAVING" });
                self.addSuggestion("AS", .keyword, "Table alias");
            },
            .after_on, .after_where, .after_and_or => {
                self.addColumns();
                self.addLogicalKeywords();
                self.addComparisonOperators();
            },
            .after_operator => {
                self.addColumns();
                self.addSuggestion("NULL", .keyword, null);
                self.addSuggestion("TRUE", .keyword, null);
                self.addSuggestion("FALSE", .keyword, null);
            },
            .after_group_by, .after_order_by => {
                self.addColumns();
                if (self.context == .after_order_by) {
                    self.addSuggestion("ASC", .keyword, "Ascending");
                    self.addSuggestion("DESC", .keyword, "Descending");
                    self.addSuggestion("NULLS FIRST", .keyword, null);
                    self.addSuggestion("NULLS LAST", .keyword, null);
                }
            },
            .after_having => {
                self.addAggregateFunctions();
                self.addComparisonOperators();
            },
            .after_insert => {
                self.addSuggestion("INTO", .keyword, null);
            },
            .after_insert_into => {
                // self.addTables();
            },
            .after_values => {
                self.addSuggestion("(", .operator, "Start values");
            },
            .after_update => {
                // self.addTables();
            },
            .after_set => {
                self.addColumns();
            },
            .after_create => {
                self.addSuggestion("TABLE", .keyword, null);
                self.addSuggestion("INDEX", .keyword, null);
                self.addSuggestion("VIEW", .keyword, null);
                self.addSuggestion("DATABASE", .keyword, null);
                self.addSuggestion("SCHEMA", .keyword, null);
                self.addSuggestion("FUNCTION", .keyword, null);
                self.addSuggestion("PROCEDURE", .keyword, null);
                self.addSuggestion("TRIGGER", .keyword, null);
                self.addSuggestion("SEQUENCE", .keyword, null);
                self.addSuggestion("TYPE", .keyword, null);
            },
            .after_alter, .after_drop => {
                self.addSuggestion("TABLE", .keyword, null);
                self.addSuggestion("INDEX", .keyword, null);
                self.addSuggestion("VIEW", .keyword, null);
                self.addSuggestion("DATABASE", .keyword, null);
                self.addSuggestion("COLUMN", .keyword, null);
                // self.addTables();
                // self.addCustomByKind(&.{.database});
            },
            .in_function => {
                self.addColumns();
                self.addSuggestion("DISTINCT", .keyword, null);
                self.addSuggestion("*", .operator, "All columns");
            },
            .after_dot => {
                self.addColumns();
                // self.addTables();
            },
            .in_parentheses => {
                self.addColumns();
                self.addSuggestion("SELECT", .clause, "Subquery");
            },
            .unknown => {
                self.addCustomByKind(&.{ .table, .column });
            },
        }

        // Always add common keywords first - these should always be available
        self.addCustomByKind(&.{ .database, .schema });
        self.addAllKeywords();
        self.addAllFunctions();

        // Filter and sort suggestions based on partial word
        self.filterSuggestions();
    }

    fn addSuggestion(self: *Self, text: []const u8, kind: SuggestionKind, detail: ?[]const u8) void {
        self.suggestions.append(.{
            .text = text,
            .kind = kind,
            .detail = detail,
            .score = 0,
        }) catch {};
    }

    fn addClauseKeywords(self: *Self, keywords: []const []const u8) void {
        for (keywords) |kw| {
            self.addSuggestion(kw, .clause, null);
        }
    }

    fn addLogicalKeywords(self: *Self) void {
        const keywords = [_][]const u8{ "AND", "OR", "NOT", "IN", "EXISTS", "BETWEEN", "LIKE", "ILIKE", "IS", "IS NOT", "IS NULL", "IS NOT NULL" };
        for (keywords) |kw| {
            self.addSuggestion(kw, .keyword, null);
        }
    }

    fn addComparisonOperators(self: *Self) void {
        self.addSuggestion("=", .operator, "Equal");
        self.addSuggestion("<>", .operator, "Not equal");
        self.addSuggestion("!=", .operator, "Not equal");
        self.addSuggestion("<", .operator, "Less than");
        self.addSuggestion(">", .operator, "Greater than");
        self.addSuggestion("<=", .operator, "Less or equal");
        self.addSuggestion(">=", .operator, "Greater or equal");
    }

    fn addAggregateFunctions(self: *Self) void {
        const funcs = [_][]const u8{ "COUNT", "SUM", "AVG", "MIN", "MAX", "ARRAY_AGG", "STRING_AGG", "JSON_AGG", "BOOL_AND", "BOOL_OR" };
        for (funcs) |f| {
            self.addSuggestion(f, .function, "Aggregate");
        }
    }

    fn addAllFunctions(self: *Self) void {
        // Aggregate
        for ([_][]const u8{ "COUNT", "SUM", "AVG", "MIN", "MAX", "ARRAY_AGG", "STRING_AGG" }) |f| {
            self.addSuggestion(f, .function, "Aggregate");
        }
        // Window
        for ([_][]const u8{ "ROW_NUMBER", "RANK", "DENSE_RANK", "NTILE", "LAG", "LEAD", "FIRST_VALUE", "LAST_VALUE" }) |f| {
            self.addSuggestion(f, .function, "Window");
        }
        // String
        for ([_][]const u8{ "CONCAT", "SUBSTRING", "LENGTH", "UPPER", "LOWER", "TRIM", "REPLACE", "SPLIT_PART" }) |f| {
            self.addSuggestion(f, .function, "String");
        }
        // Numeric
        for ([_][]const u8{ "ABS", "CEIL", "FLOOR", "ROUND", "TRUNC", "MOD", "POWER", "SQRT" }) |f| {
            self.addSuggestion(f, .function, "Numeric");
        }
        // Date/Time
        for ([_][]const u8{ "NOW", "CURRENT_DATE", "CURRENT_TIMESTAMP", "DATE_TRUNC", "EXTRACT", "AGE", "TO_CHAR", "TO_DATE" }) |f| {
            self.addSuggestion(f, .function, "Date/Time");
        }
        // Conditional
        for ([_][]const u8{ "COALESCE", "NULLIF", "CASE", "GREATEST", "LEAST" }) |f| {
            self.addSuggestion(f, .function, "Conditional");
        }
        // Type conversion
        for ([_][]const u8{ "CAST", "CONVERT" }) |f| {
            self.addSuggestion(f, .function, "Type");
        }
    }

    fn addAllKeywords(self: *Self) void {
        const keywords = [_][]const u8{
            "SELECT",     "FROM",   "WHERE",    "JOIN",       "LEFT",   "RIGHT",     "INNER",
            "OUTER",      "CROSS",  "FULL",     "ON",         "AND",    "OR",        "NOT",
            "IN",         "EXISTS", "BETWEEN",  "LIKE",       "IS",     "NULL",      "TRUE",
            "FALSE",      "ORDER",  "BY",       "GROUP",      "HAVING", "LIMIT",     "OFFSET",
            "UNION",      "ALL",    "DISTINCT", "AS",         "INSERT", "INTO",      "VALUES",
            "UPDATE",     "DELETE", "SET",      "CREATE",     "DROP",   "ALTER",     "TABLE",
            "INDEX",      "VIEW",   "IF",       "ELSE",       "THEN",   "END",       "CASE",
            "WHEN",       "BEGIN",  "COMMIT",   "ROLLBACK",   "WITH",   "RETURNING", "CASCADE",
            "PRIMARY",    "KEY",    "FOREIGN",  "REFERENCES", "UNIQUE", "CHECK",     "DEFAULT",
            "CONSTRAINT", "ASC",    "DESC",     "NULLS",      "FIRST",  "LAST",
        };
        for (keywords) |kw| {
            self.addSuggestion(kw, .keyword, null);
        }
    }

    fn addColumns(self: *Self) void {
        if (self.hasCustomKind(.column)) {
            self.addCustomByKind(&.{.column});
        } else {
            self.addSuggestion("id", .column, "Column");
            self.addSuggestion("name", .column, "Column");
            self.addSuggestion("created_at", .column, "Column");
            self.addSuggestion("updated_at", .column, "Column");
            self.addSuggestion("status", .column, "Column");
            self.addSuggestion("type", .column, "Column");
            self.addSuggestion("user_id", .column, "Column");
        }
    }

    fn addTables(self: *Self) void {
        if (self.hasCustomKind(.table)) {
            self.addCustomByKind(&.{.table});
        } else {
            self.addSuggestion("users", .table, "Table");
            self.addSuggestion("orders", .table, "Table");
            self.addSuggestion("products", .table, "Table");
            self.addSuggestion("customers", .table, "Table");
            self.addSuggestion("transactions", .table, "Table");
        }
    }

    fn extractPartialWord(self: *Self, text: []const u8, cursor_pos: usize) void {
        if (cursor_pos == 0 or text.len == 0) {
            self.partial_word = "";
            self.partial_start = 0;
            return;
        }

        // Clamp cursor_pos to text length
        const safe_cursor = @min(cursor_pos, text.len);

        var start = safe_cursor;
        while (start > 0) {
            const c = text[start - 1];
            if (isWhitespace(c) or isPunctuation(c)) {
                break;
            }
            start -= 1;
        }

        self.partial_start = start;
        self.partial_word = if (start < safe_cursor) text[start..safe_cursor] else "";
    }

    fn filterSuggestions(self: *Self) void {
        self.filtered.clearRetainingCapacity();

        // If no partial word, show top suggestions
        if (self.partial_word.len == 0) {
            const count = @min(self.suggestions.items.len, self.max_suggestions);
            for (self.suggestions.items[0..count]) |s| {
                self.filtered.append(s) catch {};
            }
            self.visible = self.filtered.items.len > 0;
            return;
        }

        // Convert partial word to uppercase for comparison
        var partial_upper_buf: [128]u8 = undefined;
        const partial_len = @min(self.partial_word.len, 128);
        for (self.partial_word[0..partial_len], 0..) |c, i| {
            partial_upper_buf[i] = std.ascii.toUpper(c);
        }
        const partial_upper = partial_upper_buf[0..partial_len];

        // Score and filter suggestions
        for (self.suggestions.items) |s| {
            // Convert suggestion text to uppercase
            var text_upper_buf: [128]u8 = undefined;
            const text_len = @min(s.text.len, 128);
            for (s.text[0..text_len], 0..) |c, i| {
                text_upper_buf[i] = std.ascii.toUpper(c);
            }
            const text_upper = text_upper_buf[0..text_len];

            var suggestion_copy = s;

            if (std.ascii.startsWithIgnoreCase(text_upper, partial_upper)) {
                // Exact prefix match - high score
                suggestion_copy.score = 100 + @as(u32, @intCast(100 - @min(s.text.len, 100)));
                self.filtered.append(suggestion_copy) catch {};
            } else if (fuzzyMatch(partial_upper, text_upper)) {
                // Fuzzy match - lower score
                suggestion_copy.score = 50 + @as(u32, @intCast(50 - @min(s.text.len, 50)));
                self.filtered.append(suggestion_copy) catch {};
            }
        }

        // Sort by score (descending)
        std.mem.sort(Suggestion, self.filtered.items, {}, struct {
            fn lessThan(_: void, a: Suggestion, b: Suggestion) bool {
                return a.score > b.score;
            }
        }.lessThan);

        // Limit results
        if (self.filtered.items.len > self.max_suggestions) {
            self.filtered.shrinkRetainingCapacity(self.max_suggestions);
        }

        self.visible = self.filtered.items.len > 0;
    }

    // ========================================================================
    // Public Interface
    // ========================================================================

    pub fn update(self: *Self, text: []const u8, cursor_pos: usize, x: f32, y: f32) void {
        self.cursor_x = x;
        self.cursor_y = y;
        self.generateSuggestions(text, cursor_pos);
        self.visible = self.filtered.items.len > 0;
        self.selected_index = 0;
    }

    pub fn show(self: *Self, text: []const u8, cursor_pos: usize, x: f32, y: f32) void {
        self.update(text, cursor_pos, x, y);
        self.visible = true;
    }

    pub fn hide(self: *Self) void {
        self.visible = false;
        self.selected_index = 0;
    }

    pub fn moveUp(self: *Self) void {
        if (self.selected_index > 0) {
            self.selected_index -= 1;
        } else if (self.filtered.items.len > 0) {
            self.selected_index = self.filtered.items.len - 1;
        }
        self.filtered.items[self.selected_index].scrollIntoView();
    }

    pub fn moveDown(self: *Self) void {
        if (self.filtered.items.len > 0) {
            self.selected_index = (self.selected_index + 1) % self.filtered.items.len;
        }
        self.filtered.items[self.selected_index].scrollIntoView();
    }

    pub fn getSelected(self: *Self) ?Suggestion {
        if (self.filtered.items.len == 0) return null;
        return self.filtered.items[self.selected_index];
    }

    pub fn getInsertText(self: *Self) ?[]const u8 {
        const selected = self.getSelected() orelse return null;
        return selected.insert_text orelse selected.text;
    }

    pub fn getPartialStart(self: *Self) usize {
        return self.partial_start;
    }

    // ========================================================================
    // Rendering
    // ========================================================================
    pub const dropdown_width: f32 = 280;

    pub fn render(self: *Self) void {
        if (!self.visible or self.filtered.items.len == 0) return;

        const item_height: f32 = 32;
        const max_height: f32 = item_height * @as(f32, @floatFromInt(@min(self.filtered.items.len, 8)));
        const padding: f32 = 4;

        // Dropdown container - positioned absolutely near cursor
        Vapor.List()
            .direction(.column)
            .pos(.tl(.px(self.cursor_y + 24), .px(self.cursor_x), .absolute))
            .height(.px(max_height + padding * 2))
            .width(.px(dropdown_width))
            .background(.hex("#1e1e1e"))
            .border(.{ .thickness = .all(1), .color = .hex("#3d3d3d"), .style = .solid })
            .radius(.all(6))
            .padding(.all(padding))
            .scroll(.scrollY())
            .children({
            // Suggestion list
            for (self.filtered.items, 0..) |*suggestion, idx| {
                const is_selected = idx == self.selected_index;

                Vapor.ListItem()
                    .ref(&suggestion.binded)
                    .height(.px(item_height))
                    .width(.percent(100))
                    .layout(.left_center)
                    .padding(.xy(8, 4))
                    .background(if (is_selected) .transparentize(.hex("#ff5700"), 0.3) else .transparent)
                    .radius(.all(4))
                    .pointer()
                    .hover(.{
                        .background = if (is_selected) .hex("#094771") else .hex("#2a2a2a"),
                    }).children({
                    // Kind icon/badge
                    Box()
                        .size(.squarePx(20))
                        .layout(.center)
                        .radius(.all(3))
                        .margin(.{ .right = 8 })
                        .children({
                        Icon(suggestion.kind.icon())
                            .font(14, 600, suggestion.kind.color())
                            .end();
                    });

                    // Suggestion text
                    Box()
                        .size(.{ .width = .grow, .height = .percent(100) })
                        .layout(.left_center)
                        .children({
                        Text(suggestion.text)
                            .fontFamily("DM Mono, monospace")
                            .font(13, if (is_selected) 500 else 400, .hex("#e0e0e0"))
                            .end();
                    });

                    // Detail text (if any)
                    if (suggestion.detail) |detail| {
                        Text(detail)
                            .font(11, 400, .hex("#888888"))
                            .margin(.{ .left = 8 })
                            .end();
                    }
                });
            }
        });

        // Hint bar at bottom
        Box()
            .pos(.tl(.px(self.cursor_y + 24 + max_height + padding * 2 + 4), .px(self.cursor_x), .absolute))
            .size(.{ .width = .px(dropdown_width), .height = .px(24) })
            .layout(.center)
            .background(.hex("#252525"))
            .radius(.all(4))
            .children({
            Text("↑↓ navigate • Tab/Enter accept • Esc dismiss")
                .font(10, 400, .hex("#666666"))
                .end();
        });
    }
};

// ============================================================================
// Helper Types and Functions
// ============================================================================

const TokenInfo = struct {
    text: []const u8,
    pos: usize,
};

fn isWhitespace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r';
}

fn isAllWhitespace(s: []const u8) bool {
    for (s) |c| {
        if (!isWhitespace(c)) return false;
    }
    return true;
}

fn isPunctuation(c: u8) bool {
    return c == '(' or c == ')' or c == ',' or c == ';' or c == '.' or c == '[' or c == ']' or c == '=' or c == '<' or c == '>' or c == '!' or c == '+' or c == '-' or c == '*' or c == '/' or c == '%';
}

fn isOperator(text: []const u8) bool {
    const ops = [_][]const u8{ "=", "<>", "!=", "<", ">", "<=", ">=", "+", "-", "*", "/", "%" };
    for (ops) |op| {
        if (std.mem.eql(u8, text, op)) return true;
    }
    return false;
}

var upper_buffer: [256]u8 = undefined;
fn toUpper(text: []const u8) []const u8 {
    const len = @min(text.len, 256);
    for (text[0..len], 0..) |c, i| {
        upper_buffer[i] = std.ascii.toUpper(c);
    }
    return upper_buffer[0..len];
}

fn isFunction(text: []const u8) bool {
    const functions = [_][]const u8{
        "COUNT",  "SUM",   "AVG",     "MIN",        "MAX",        "CONCAT",    "SUBSTRING",
        "LENGTH", "UPPER", "LOWER",   "TRIM",       "REPLACE",    "COALESCE",  "NULLIF",
        "CAST",   "NOW",   "EXTRACT", "DATE_TRUNC", "ROW_NUMBER", "RANK",      "LAG",
        "LEAD",   "ABS",   "CEIL",    "FLOOR",      "ROUND",      "ARRAY_AGG", "STRING_AGG",
    };
    for (functions) |f| {
        if (std.mem.eql(u8, text, f)) return true;
    }
    return false;
}

fn fuzzyMatch(pattern: []const u8, text: []const u8) bool {
    if (pattern.len == 0) return true;
    if (pattern.len > text.len) return false;

    var pi: usize = 0;
    for (text) |c| {
        if (c == pattern[pi]) {
            pi += 1;
            if (pi == pattern.len) return true;
        }
    }
    return false;
}

// ============================================================================
// Tests
// ============================================================================

test "context detection - initial" {
    var ac = SQLAutoComplete.init(std.testing.allocator);
    defer ac.deinit();

    const ctx = ac.detectContext("", 0);
    try std.testing.expectEqual(SQLContext.initial, ctx);
}

test "context detection - after SELECT" {
    var ac = SQLAutoComplete.init(std.testing.allocator);
    defer ac.deinit();

    const ctx = ac.detectContext("SELECT ", 7);
    try std.testing.expectEqual(SQLContext.after_select, ctx);
}

test "context detection - after FROM" {
    var ac = SQLAutoComplete.init(std.testing.allocator);
    defer ac.deinit();

    const ctx = ac.detectContext("SELECT * FROM ", 14);
    try std.testing.expectEqual(SQLContext.after_from, ctx);
}

test "suggestion filtering - prefix match" {
    var ac = SQLAutoComplete.init(std.testing.allocator);
    defer ac.deinit();

    ac.generateSuggestions("SEL", 3);

    var found_select = false;
    for (ac.filtered.items) |s| {
        if (std.mem.eql(u8, s.text, "SELECT")) {
            found_select = true;
            break;
        }
    }
    try std.testing.expect(found_select);
}

test "fuzzy match" {
    try std.testing.expect(fuzzyMatch("SLT", "SELECT"));
    try std.testing.expect(fuzzyMatch("CNT", "COUNT"));
    try std.testing.expect(!fuzzyMatch("XYZ", "SELECT"));
}
