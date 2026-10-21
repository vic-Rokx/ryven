const std = @import("std");
const Allocator = std.mem.Allocator;
const Vapor = @import("vapor");

const Box = Vapor.Box;
const Text = Vapor.Text;
const CtxButton = Vapor.Button;
const Icon = Vapor.Icon;
const Graphic = Vapor.Graphic;
const List = Vapor.List;
const ListItem = Vapor.ListItem;
const Opaque = @import("opaque-ui");
const Tooltip = Opaque.Tooltip;

const svg_bug =
    \\<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" fill="white" class="bi bi-bug-fill" viewBox="0 0 16 16">
    \\  <path d="M4.978.855a.5.5 0 1 0-.956.29l.41 1.352A5 5 0 0 0 3 6h10a5 5 0 0 0-1.432-3.503l.41-1.352a.5.5 0 1 0-.956-.29l-.291.956A5 5 0 0 0 8 1a5 5 0 0 0-2.731.811l-.29-.956z"/>
    \\  <path d="M13 6v1H8.5v8.975A5 5 0 0 0 13 11h.5a.5.5 0 0 1 .5.5v.5a.5.5 0 1 0 1 0v-.5a1.5 1.5 0 0 0-1.5-1.5H13V9h1.5a.5.5 0 0 0 0-1H13V7h.5A1.5 1.5 0 0 0 15 5.5V5a.5.5 0 0 0-1 0v.5a.5.5 0 0 1-.5.5zm-5.5 9.975V7H3V6h-.5a.5.5 0 0 1-.5-.5V5a.5.5 0 0 0-1 0v.5A1.5 1.5 0 0 0 2.5 7H3v1H1.5a.5.5 0 0 0 0 1H3v1h-.5A1.5 1.5 0 0 0 1 11.5v.5a.5.5 0 1 0 1 0v-.5a.5.5 0 0 1 .5-.5H3a5 5 0 0 0 4.5 4.975"/>
    \\</svg>
;

// ============================================================================
// Color Type (compatible with Vapor's color system)
// ============================================================================

pub const Color = union(enum) {
    hex: []const u8,
    palette: PaletteColor,
    transparent,

    pub const PaletteColor = enum {
        code_text_color,
        code_keyword_color,
        code_function_color,
        code_string_color,
        code_number_color,
        code_comment_color,
        code_type_color,
        code_builtin_color,
        code_operator_color,
        code_tint_color,
    };

    pub fn eql(self: Color, other: Color) bool {
        return switch (self) {
            .hex => |h| switch (other) {
                .hex => |oh| std.mem.eql(u8, h, oh),
                else => false,
            },
            .palette => |p| switch (other) {
                .palette => |op| p == op,
                else => false,
            },
            .transparent => other == .transparent,
        };
    }
};

// ============================================================================
// Token Types for SQL
// ============================================================================

pub const TokenType = enum {
    keyword, // SELECT, FROM, WHERE, etc.
    clause_keyword, // Major clause keywords (SELECT, FROM, WHERE, etc.)
    function, // COUNT, SUM, AVG, etc.
    data_type, // INT, VARCHAR, TEXT, etc.
    string, // 'string literals'
    number, // 123, 45.67
    comment, // -- single line or /* multi-line */
    operator, // =, <>, >=, etc.
    identifier, // column names, table names
    punctuation, // (, ), ,, ;
    whitespace,
    newline,
    parameter, // :param, @param, $1, ?
    star, // * (special for SELECT *)
};

pub const Token = struct {
    type: TokenType,
    text: []const u8,
    color: Color,
    line: usize,
    column: usize,
};

// ============================================================================
// Coalesced Token Span for optimized rendering
// ============================================================================

pub const ColorCategory = enum {
    default,
    keyword,
    clause_keyword,
    operator,
    function,
    string,
    number,
    comment,
    data_type,
    parameter,
    punctuation,
    transparent,
};

pub const CoalescedSpan = struct {
    text: []const u8,
    category: ColorCategory,
    token_type: TokenType,
    start_line: usize,
    start_column: usize,
    has_error: bool,
    is_added: bool = false,
    is_removed: bool = false,
};

// ============================================================================
// AST Node Types
// ============================================================================

pub const NodeType = enum {
    root,
    line,
    token,
    error_annotation,
};

pub const Node = struct {
    tag: NodeType,
    data: union {
        root: void,
        line: struct {
            number: usize,
            indent: usize,
            is_added: bool,
            is_removed: bool,
        },
        token: Token,
        error_annotation: struct {
            message: []const u8,
            start_pos: usize,
            end_pos: usize,
            line: usize,
            column: usize,
        },
    },
    child: ?*Node,
    next: ?*Node,
};

// ============================================================================
// SQL Keywords
// ============================================================================

// Major clause keywords (displayed prominently)
const clause_keywords = [_][]const u8{
    "SELECT",      "FROM",       "WHERE",     "JOIN",       "LEFT",    "RIGHT",
    "INNER",       "OUTER",      "CROSS",     "FULL",       "ON",      "AND",
    "OR",          "NOT",        "IN",        "EXISTS",     "BETWEEN", "LIKE",
    "IS",          "NULL",       "TRUE",      "FALSE",      "ORDER",   "BY",
    "GROUP",       "HAVING",     "LIMIT",     "OFFSET",     "UNION",   "ALL",
    "INTERSECT",   "EXCEPT",     "AS",        "DISTINCT",   "INTO",    "VALUES",
    "INSERT",      "UPDATE",     "DELETE",    "SET",        "CREATE",  "DROP",
    "ALTER",       "TABLE",      "INDEX",     "VIEW",       "TRIGGER", "PROCEDURE",
    "FUNCTION",    "DATABASE",   "SCHEMA",    "IF",         "ELSE",    "THEN",
    "END",         "CASE",       "WHEN",      "BEGIN",      "COMMIT",  "ROLLBACK",
    "TRANSACTION", "WITH",       "RECURSIVE", "RETURNING",  "CASCADE", "RESTRICT",
    "PRIMARY",     "KEY",        "FOREIGN",   "REFERENCES", "UNIQUE",  "CHECK",
    "DEFAULT",     "CONSTRAINT", "ADD",       "COLUMN",     "RENAME",  "TO",
    "GRANT",       "REVOKE",     "TRUNCATE",  "EXPLAIN",    "ANALYZE", "VACUUM",
    "OVER",        "PARTITION",  "WINDOW",    "ROWS",       "RANGE",   "UNBOUNDED",
    "PRECEDING",   "FOLLOWING",  "CURRENT",   "ROW",        "FETCH",   "FIRST",
    "NEXT",        "ONLY",       "LATERAL",   "NATURAL",    "USING",   "ASC",
    "DESC",        "NULLS",      "LAST",      "ILIKE",      "SIMILAR", "ESCAPE",
    "COLLATE",     "CAST",       "ARRAY",     "ANY",        "SOME",
};

// SQL built-in functions
const sql_functions = [_][]const u8{
    // Aggregate functions
    "COUNT",             "SUM",                "AVG",               "MIN",               "MAX",
    "ARRAY_AGG",         "STRING_AGG",         "JSON_AGG",          "JSONB_AGG",         "BOOL_AND",
    "BOOL_OR",           "BIT_AND",            "BIT_OR",            "EVERY",
    // Window functions
                "ROW_NUMBER",
    "RANK",              "DENSE_RANK",         "NTILE",             "LAG",               "LEAD",
    "FIRST_VALUE",       "LAST_VALUE",         "NTH_VALUE",
    // String functions
            "CONCAT",            "SUBSTRING",
    "SUBSTR",            "LENGTH",             "CHAR_LENGTH",       "UPPER",             "LOWER",
    "TRIM",              "LTRIM",              "RTRIM",             "REPLACE",           "POSITION",
    "SPLIT_PART",        "REGEXP_REPLACE",     "REGEXP_MATCH",      "LEFT",              "RIGHT",
    "LPAD",              "RPAD",               "REVERSE",           "INITCAP",           "REPEAT",
    "TRANSLATE",         "ASCII",              "CHR",               "FORMAT",            "QUOTE_LITERAL",
    "QUOTE_IDENT",
    // Numeric functions
          "ABS",                "CEIL",              "CEILING",           "FLOOR",
    "ROUND",             "TRUNC",              "MOD",               "POWER",             "SQRT",
    "EXP",               "LN",                 "LOG",               "SIGN",              "RANDOM",
    "GREATEST",          "LEAST",              "PI",                "DEGREES",           "RADIANS",
    // Date/Time functions
    "NOW",               "CURRENT_DATE",       "CURRENT_TIME",      "CURRENT_TIMESTAMP", "DATE_TRUNC",
    "DATE_PART",         "EXTRACT",            "AGE",               "INTERVAL",          "TO_DATE",
    "TO_TIMESTAMP",      "TO_CHAR",            "TIMEZONE",          "MAKE_DATE",         "MAKE_TIME",
    "MAKE_TIMESTAMP",
    // Type conversion
       "CAST",               "CONVERT",           "COALESCE",          "NULLIF",
    "GREATEST",          "LEAST",              "DECODE",
    // JSON functions
               "JSON_BUILD_OBJECT", "JSON_BUILD_ARRAY",
    "JSON_OBJECT",       "JSONB_BUILD_OBJECT", "JSONB_BUILD_ARRAY", "JSON_EXTRACT_PATH", "JSONB_EXTRACT_PATH",
    "JSON_ARRAY_LENGTH", "JSONB_ARRAY_LENGTH", "JSON_TYPEOF",       "JSONB_TYPEOF",      "JSON_POPULATE_RECORD",
    // Conditional
    "CASE",              "COALESCE",           "NULLIF",            "IIF",               "IFNULL",
    "NVL",               "NVL2",               "DECODE",
    // Misc
               "GENERATE_SERIES",   "UNNEST",
    "ARRAY_LENGTH",      "ARRAY_POSITION",     "ARRAY_REMOVE",      "ARRAY_REPLACE",     "ARRAY_CAT",
};

// SQL data types
const data_types = [_][]const u8{
    // Numeric types
    "INT",       "INTEGER",   "SMALLINT",  "BIGINT",      "TINYINT",
    "DECIMAL",   "NUMERIC",   "REAL",      "FLOAT",       "DOUBLE",
    "PRECISION", "SERIAL",    "BIGSERIAL", "SMALLSERIAL", "MONEY",
    // Character types
    "CHAR",      "CHARACTER", "VARCHAR",   "TEXT",        "NCHAR",
    "NVARCHAR",  "NTEXT",     "CLOB",
    // Binary types
         "BINARY",      "VARBINARY",
    "BYTEA",     "BLOB",      "BIT",       "VARBIT",
    // Boolean
         "BOOLEAN",
    "BOOL",
    // Date/Time types
         "DATE",      "TIME",      "TIMESTAMP",   "TIMESTAMPTZ",
    "TIMETZ",    "INTERVAL",  "DATETIME",  "DATETIME2",   "SMALLDATETIME",
    // UUID
    "UUID",      "GUID",
    // JSON types
         "JSON",      "JSONB",       "XML",
    // Array
    "ARRAY",
    // Geometric types (PostgreSQL)
        "POINT",     "LINE",      "LSEG",        "BOX",
    "PATH",      "POLYGON",   "CIRCLE",
    // Network types
       "INET",        "CIDR",
    "MACADDR",   "MACADDR8",
    // Range types
     "INT4RANGE", "INT8RANGE",   "NUMRANGE",
    "TSRANGE",   "TSTZRANGE", "DATERANGE",
    // Special
    "VOID",        "RECORD",
    "TRIGGER",   "CURSOR",
};

// ============================================================================
// SQL Tokenizer
// ============================================================================

pub const Tokenizer = struct {
    source: []const u8,
    pos: usize,
    line: usize,
    column: usize,

    pub fn init(source: []const u8) Tokenizer {
        return .{
            .source = source,
            .pos = 0,
            .line = 1,
            .column = 1,
        };
    }

    pub fn next(self: *Tokenizer) ?Token {
        if (self.isAtEnd()) return null;

        const start_pos = self.pos;
        const start_line = self.line;
        const start_col = self.column;

        const char = self.peek();

        // Newline
        if (char == '\n') {
            _ = self.advance();
            self.line += 1;
            self.column = 1;
            return .{
                .type = .newline,
                .text = self.source[start_pos..self.pos],
                .color = .transparent,
                .line = start_line,
                .column = start_col,
            };
        }

        // Whitespace (excluding newline)
        if (isWhitespace(char) and char != '\n') {
            while (!self.isAtEnd() and isWhitespace(self.peek()) and self.peek() != '\n') {
                _ = self.advance();
            }
            return .{
                .type = .whitespace,
                .text = self.source[start_pos..self.pos],
                .color = .transparent,
                .line = start_line,
                .column = start_col,
            };
        }

        // Single-line comment (-- comment)
        if (char == '-' and self.peekNext() == '-') {
            while (!self.isAtEnd() and self.peek() != '\n') {
                _ = self.advance();
            }
            return .{
                .type = .comment,
                .text = self.source[start_pos..self.pos],
                .color = .{ .palette = .code_comment_color },
                .line = start_line,
                .column = start_col,
            };
        }

        // Multi-line comment (/* comment */)
        if (char == '/' and self.peekNext() == '*') {
            _ = self.advance(); // consume /
            _ = self.advance(); // consume *
            while (!self.isAtEnd()) {
                if (self.peek() == '*' and self.peekNext() == '/') {
                    _ = self.advance();
                    _ = self.advance();
                    break;
                }
                if (self.peek() == '\n') {
                    self.line += 1;
                    self.column = 0;
                }
                _ = self.advance();
            }
            return .{
                .type = .comment,
                .text = self.source[start_pos..self.pos],
                .color = .{ .palette = .code_comment_color },
                .line = start_line,
                .column = start_col,
            };
        }

        // String literals (single quotes)
        if (char == '\'') {
            return self.tokenizeString(start_pos, start_line, start_col);
        }

        // Double-quoted identifiers
        if (char == '"') {
            return self.tokenizeQuotedIdentifier(start_pos, start_line, start_col);
        }

        // Backtick-quoted identifiers (MySQL style)
        if (char == '`') {
            return self.tokenizeBacktickIdentifier(start_pos, start_line, start_col);
        }

        // Numbers
        if (std.ascii.isDigit(char) or (char == '.' and self.pos + 1 < self.source.len and std.ascii.isDigit(self.source[self.pos + 1]))) {
            return self.tokenizeNumber(start_pos, start_line, start_col);
        }

        // Parameters (:param, @param, $1, ?)
        if (char == ':' or char == '@' or char == '$' or char == '?') {
            return self.tokenizeParameter(start_pos, start_line, start_col);
        }

        // Star (special handling for SELECT *)
        if (char == '*') {
            _ = self.advance();
            return .{
                .type = .star,
                .text = self.source[start_pos..self.pos],
                .color = .{ .palette = .code_operator_color },
                .line = start_line,
                .column = start_col,
            };
        }

        // Identifiers and keywords
        if (std.ascii.isAlphabetic(char) or char == '_') {
            return self.tokenizeIdentifier(start_pos, start_line, start_col);
        }

        // Operators and punctuation
        return self.tokenizeOperator(start_pos, start_line, start_col);
    }

    fn tokenizeString(self: *Tokenizer, start_pos: usize, start_line: usize, start_col: usize) Token {
        _ = self.advance(); // consume opening quote
        var terminated = false;
        while (!self.isAtEnd()) {
            const c = self.peek();
            if (c == '\'') {
                // Check for escaped quote ('')
                if (self.peekNext() == '\'') {
                    _ = self.advance();
                    _ = self.advance();
                    continue;
                }
                _ = self.advance();
                terminated = true;
                break;
            }
            // Stop at newline — don't let unterminated strings consume multiple lines
            if (c == '\n') {
                break;
            }
            _ = self.advance();
        }
        return .{
            .type = .string,
            .text = self.source[start_pos..self.pos],
            .color = .{ .palette = .code_string_color },
            .line = start_line,
            .column = start_col,
        };
    }
    fn tokenizeQuotedIdentifier(self: *Tokenizer, start_pos: usize, start_line: usize, start_col: usize) Token {
        _ = self.advance(); // consume opening quote
        while (!self.isAtEnd() and self.peek() != '"') {
            if (self.peek() == '\n') break;
            _ = self.advance();
        }
        if (!self.isAtEnd() and self.peek() == '"') {
            _ = self.advance();
        }
        return .{
            .type = .identifier,
            .text = self.source[start_pos..self.pos],
            .color = .{ .palette = .code_text_color },
            .line = start_line,
            .column = start_col,
        };
    }

    fn tokenizeBacktickIdentifier(self: *Tokenizer, start_pos: usize, start_line: usize, start_col: usize) Token {
        _ = self.advance(); // consume opening backtick
        while (!self.isAtEnd() and self.peek() != '`') {
            if (self.peek() == '\n') break;
            _ = self.advance();
        }
        if (!self.isAtEnd() and self.peek() == '`') {
            _ = self.advance();
        }
        return .{
            .type = .identifier,
            .text = self.source[start_pos..self.pos],
            .color = .{ .palette = .code_text_color },
            .line = start_line,
            .column = start_col,
        };
    }

    fn tokenizeNumber(self: *Tokenizer, start_pos: usize, start_line: usize, start_col: usize) Token {
        // Integer part
        while (!self.isAtEnd() and std.ascii.isDigit(self.peek())) {
            _ = self.advance();
        }
        // Decimal part
        if (!self.isAtEnd() and self.peek() == '.' and self.pos + 1 < self.source.len and std.ascii.isDigit(self.source[self.pos + 1])) {
            _ = self.advance(); // consume .
            while (!self.isAtEnd() and std.ascii.isDigit(self.peek())) {
                _ = self.advance();
            }
        }
        // Scientific notation
        if (!self.isAtEnd() and (self.peek() == 'e' or self.peek() == 'E')) {
            _ = self.advance();
            if (!self.isAtEnd() and (self.peek() == '+' or self.peek() == '-')) {
                _ = self.advance();
            }
            while (!self.isAtEnd() and std.ascii.isDigit(self.peek())) {
                _ = self.advance();
            }
        }
        return .{
            .type = .number,
            .text = self.source[start_pos..self.pos],
            .color = .{ .palette = .code_number_color },
            .line = start_line,
            .column = start_col,
        };
    }

    fn tokenizeParameter(self: *Tokenizer, start_pos: usize, start_line: usize, start_col: usize) Token {
        const first_char = self.advance();

        if (first_char == '?') {
            // ? placeholder (positional)
            return .{
                .type = .parameter,
                .text = self.source[start_pos..self.pos],
                .color = .{ .palette = .code_tint_color },
                .line = start_line,
                .column = start_col,
            };
        }

        if (first_char == '$') {
            // $1, $2, etc. (PostgreSQL positional)
            while (!self.isAtEnd() and std.ascii.isDigit(self.peek())) {
                _ = self.advance();
            }
        } else {
            // :param or @param (named parameter)
            while (!self.isAtEnd() and (std.ascii.isAlphanumeric(self.peek()) or self.peek() == '_')) {
                _ = self.advance();
            }
        }

        return .{
            .type = .parameter,
            .text = self.source[start_pos..self.pos],
            .color = .{ .palette = .code_tint_color },
            .line = start_line,
            .column = start_col,
        };
    }

    fn tokenizeIdentifier(self: *Tokenizer, start_pos: usize, start_line: usize, start_col: usize) Token {
        while (!self.isAtEnd() and (std.ascii.isAlphanumeric(self.peek()) or self.peek() == '_')) {
            _ = self.advance();
        }

        const text = self.source[start_pos..self.pos];

        // Convert to uppercase for keyword matching
        var upper_buf: [128]u8 = undefined;
        const len = @min(text.len, 128);
        for (text[0..len], 0..) |c, i| {
            upper_buf[i] = std.ascii.toUpper(c);
        }
        const upper_text = upper_buf[0..len];

        // Check if it's a clause keyword
        if (isClauseKeyword(upper_text)) {
            return .{
                .type = .clause_keyword,
                .text = text,
                .color = .{ .palette = .code_keyword_color },
                .line = start_line,
                .column = start_col,
            };
        }

        // Check if it's a function (followed by parenthesis)
        var lookahead = self.pos;
        while (lookahead < self.source.len and isWhitespace(self.source[lookahead])) {
            lookahead += 1;
        }

        if (isSQLFunction(upper_text)) {
            return .{
                .type = .function,
                .text = text,
                .color = .{ .palette = .code_function_color },
                .line = start_line,
                .column = start_col,
            };
        }

        // Check if it's a data type
        if (isDataType(upper_text)) {
            return .{
                .type = .data_type,
                .text = text,
                .color = .{ .palette = .code_type_color },
                .line = start_line,
                .column = start_col,
            };
        }

        // Regular identifier
        return .{
            .type = .identifier,
            .text = text,
            .color = .{ .palette = .code_text_color },
            .line = start_line,
            .column = start_col,
        };
    }

    fn tokenizeOperator(self: *Tokenizer, start_pos: usize, start_line: usize, start_col: usize) Token {
        const char = self.advance();
        const next_c = if (!self.isAtEnd()) self.peek() else 0;

        // Multi-character operators
        switch (char) {
            '<' => if (next_c == '>' or next_c == '=' or next_c == '<') {
                _ = self.advance();
            },
            '>' => if (next_c == '=' or next_c == '>') {
                _ = self.advance();
            },
            '!' => if (next_c == '=') {
                _ = self.advance();
            },
            '|' => if (next_c == '|') {
                _ = self.advance();
            },
            ':' => if (next_c == ':') {
                _ = self.advance(); // PostgreSQL type cast ::
            },
            '-' => if (next_c == '>') {
                _ = self.advance();
                if (!self.isAtEnd() and self.peek() == '>') {
                    _ = self.advance(); // ->> JSON operator
                }
            },
            '#' => if (next_c == '>' or next_c == '-') {
                _ = self.advance();
                if (!self.isAtEnd() and self.peek() == '>') {
                    _ = self.advance();
                }
            },
            else => {},
        }

        // Punctuation check
        const is_punctuation = char == '(' or char == ')' or char == ',' or char == ';' or char == '[' or char == ']';

        return .{
            .type = if (is_punctuation) .punctuation else .operator,
            .text = self.source[start_pos..self.pos],
            .color = .{ .palette = .code_operator_color },
            .line = start_line,
            .column = start_col,
        };
    }

    fn isAtEnd(self: *const Tokenizer) bool {
        return self.pos >= self.source.len;
    }

    fn peek(self: *const Tokenizer) u8 {
        if (self.isAtEnd()) return 0;
        return self.source[self.pos];
    }

    fn peekNext(self: *const Tokenizer) u8 {
        if (self.pos + 1 >= self.source.len) return 0;
        return self.source[self.pos + 1];
    }

    fn advance(self: *Tokenizer) u8 {
        if (self.isAtEnd()) return 0;
        const char = self.source[self.pos];
        self.pos += 1;
        self.column += 1;
        return char;
    }
};

// ============================================================================
// Parser - Builds AST from tokens
// ============================================================================

pub const Parser = struct {
    allocator: Allocator,
    tokenizer: Tokenizer,

    pub fn init(allocator: Allocator, source: []const u8) Parser {
        return .{
            .allocator = allocator,
            .tokenizer = Tokenizer.init(source),
        };
    }

    pub fn parse(self: *Parser) !*Node {
        const root = try self.createNode(.root);

        var current_line: ?*Node = null;
        var current_line_number: usize = 1;
        var last_token_in_line: ?*Node = null;

        current_line = try self.createLineNode(current_line_number);
        root.child = current_line;

        while (self.tokenizer.next()) |token| {
            if (token.type == .newline) {
                const new_line = try self.createLineNode(current_line_number + 1);
                current_line_number += 1;

                if (current_line) |line| {
                    line.next = new_line;
                }
                current_line = new_line;
                last_token_in_line = null;
            } else {
                const token_node = try self.createTokenNode(token);

                if (last_token_in_line) |last| {
                    last.next = token_node;
                } else if (current_line) |line| {
                    line.child = token_node;
                }
                last_token_in_line = token_node;
            }
        }

        return root;
    }

    fn createNode(self: *Parser, tag: NodeType) !*Node {
        const node = try self.allocator.create(Node);
        node.* = .{
            .tag = tag,
            .data = .{ .root = {} },
            .child = null,
            .next = null,
        };
        return node;
    }

    fn createLineNode(self: *Parser, line_number: usize) !*Node {
        const node = try self.allocator.create(Node);
        node.* = .{
            .tag = .line,
            .data = .{
                .line = .{
                    .number = line_number,
                    .indent = 0,
                    .is_added = false,
                    .is_removed = false,
                },
            },
            .child = null,
            .next = null,
        };
        return node;
    }

    fn createTokenNode(self: *Parser, token: Token) !*Node {
        const node = try self.allocator.create(Node);
        node.* = .{
            .tag = .token,
            .data = .{ .token = token },
            .child = null,
            .next = null,
        };
        return node;
    }
};

// ============================================================================
// SQL Syntax Highlighter
// ============================================================================

const ErrorAnnotation = struct {
    line: usize,
    column: usize,
    message: []const u8,
};

pub const SQLHighlighter = struct {
    allocator: Allocator,
    root: ?*Node,
    /// Freed by `recompile`, so never `undefined`: the first keystroke may
    /// come before any `parse`.
    local_copy_code: []const u8 = "",
    show_cpy_btn: bool = false,
    use_cpy_btn: bool = true,
    errors: std.AutoHashMap(usize, ErrorAnnotation),
    show_toolbar: bool = false,
    coalesced_lines: ?[][]CoalescedSpan = null,

    pub fn init(allocator: Allocator) SQLHighlighter {
        return .{
            .allocator = allocator,
            .root = null,
            .errors = std.AutoHashMap(usize, ErrorAnnotation).init(allocator),
            .coalesced_lines = null,
        };
    }

    pub fn deinit(self: *SQLHighlighter) void {
        if (self.coalesced_lines) |lines| {
            for (lines) |line| {
                self.allocator.free(line);
            }
            self.allocator.free(lines);
        }
        self.errors.deinit();
    }

    pub fn parse(self: *SQLHighlighter, source: []const u8) !void {
        var parser = Parser.init(self.allocator, source);
        const new_source = self.allocator.dupe(u8, source) catch |err| {
            std.log.err("Failed to duplicate source: {any}", .{err});
            unreachable;
        };
        self.local_copy_code = new_source;
        self.root = try parser.parse();
        try self.buildCoalescedSpans();
    }

    pub fn recompile(self: *SQLHighlighter, source: []const u8) !void {
        const new_source = self.allocator.dupe(u8, source) catch unreachable;
        self.allocator.free(self.local_copy_code);
        self.local_copy_code = new_source;

        var parser = Parser.init(self.allocator, self.local_copy_code);
        self.root = try parser.parse();
        try self.buildCoalescedSpans();
    }

    fn buildCoalescedSpans(self: *SQLHighlighter) !void {
        if (self.root == null) return;

        if (self.coalesced_lines) |old_lines| {
            for (old_lines) |line| {
                self.allocator.free(line);
            }
            self.allocator.free(old_lines);
            self.coalesced_lines = null;
        }

        var line_count: usize = 0;
        var line_iter = self.root.?.child;
        while (line_iter) |line| : (line_iter = line.next) {
            line_count += 1;
        }

        var lines = try self.allocator.alloc([]CoalescedSpan, line_count);
        errdefer self.allocator.free(lines);

        var line_idx: usize = 0;
        line_iter = self.root.?.child;

        while (line_iter) |line_node| : (line_iter = line_node.next) {
            var spans = std.array_list.Managed(CoalescedSpan).init(self.allocator);
            errdefer spans.deinit();

            var token_iter = line_node.child;
            var current_span: ?CoalescedSpan = null;

            while (token_iter) |token_node| : (token_iter = token_node.next) {
                if (token_node.tag != .token) continue;

                const token = token_node.data.token;
                const category = getColorCategory(token);
                if (category == .transparent) continue;

                const has_error = self.errors.contains(token.line + token.column);

                var merged = false;
                if (current_span) |*span| {
                    const prev_end_ptr = @intFromPtr(span.text.ptr) + span.text.len;
                    const current_start_ptr = @intFromPtr(token.text.ptr);

                    if (!span.has_error and !has_error and
                        span.category == category and
                        prev_end_ptr == current_start_ptr)
                    {
                        span.text = span.text.ptr[0 .. span.text.len + token.text.len];
                        merged = true;
                    }
                }

                if (!merged) {
                    if (current_span) |span| {
                        try spans.append(span);
                    }
                    current_span = CoalescedSpan{
                        .text = token.text,
                        .category = category,
                        .token_type = token.type,
                        .start_line = token.line,
                        .start_column = token.column,
                        .has_error = has_error,
                    };
                }
            }

            if (current_span) |span| {
                try spans.append(span);
            }

            lines[line_idx] = try spans.toOwnedSlice();
            line_idx += 1;
        }
        self.coalesced_lines = lines;
    }

    fn getColorCategory(token: Token) ColorCategory {
        return switch (token.type) {
            .keyword, .clause_keyword => .keyword,
            .function => .function,
            .data_type => .data_type,
            .string => .string,
            .number => .number,
            .comment => .comment,
            .parameter => .parameter,
            .operator, .punctuation, .star => .operator,
            .newline => .transparent,
            .identifier, .whitespace => .default,
        };
    }

    // ========================================================================
    // SQL Validation
    // ========================================================================

    pub fn validateSQL(self: *SQLHighlighter) !void {
        self.errors.clearRetainingCapacity();

        if (self.root == null) return;

        var paren_count: i32 = 0;
        var last_significant_token: ?Token = null;
        var in_select: bool = false;
        var has_from: bool = false;
        var expecting_value: bool = false;
        var last_was_comma: bool = false;
        var in_insert: bool = false;
        var in_values: bool = false;

        var line_iter = self.root.?.child;
        while (line_iter) |line| {
            var token_iter = line.child;
            while (token_iter) |token_node| {
                if (token_node.tag == .token) {
                    const token = token_node.data.token;

                    // Skip whitespace and newlines for validation
                    if (token.type == .whitespace or token.type == .newline) {
                        token_iter = token_node.next;
                        continue;
                    }

                    // Get uppercase version of text for comparison
                    var upper_buf: [128]u8 = undefined;
                    const len = @min(token.text.len, 128);
                    for (token.text[0..len], 0..) |c, i| {
                        upper_buf[i] = std.ascii.toUpper(c);
                    }
                    const upper_text = upper_buf[0..len];

                    // Check for unterminated strings
                    if (token.type == .string) {
                        if (!std.mem.endsWith(u8, token.text, "'")) {
                            try self.addError(token, "Unterminated string literal");
                        }
                    }

                    // Track parentheses
                    if (std.mem.eql(u8, token.text, "(")) {
                        paren_count += 1;
                        expecting_value = true;
                    }
                    if (std.mem.eql(u8, token.text, ")")) {
                        paren_count -= 1;
                        if (paren_count < 0) {
                            try self.addError(token, "Unmatched closing parenthesis");
                        }
                        expecting_value = false;
                    }

                    // Track SELECT statement structure
                    if (std.mem.eql(u8, upper_text, "SELECT")) {
                        in_select = true;
                        has_from = false;
                        in_insert = false;
                    }

                    if (std.mem.eql(u8, upper_text, "INSERT")) {
                        in_insert = true;
                        in_select = false;
                    }

                    if (std.mem.eql(u8, upper_text, "VALUES")) {
                        in_values = true;
                    }

                    if (std.mem.eql(u8, upper_text, "FROM")) {
                        has_from = true;
                    }

                    // Check for double commas
                    if (std.mem.eql(u8, token.text, ",")) {
                        if (last_was_comma) {
                            try self.addError(token, "Unexpected comma");
                        }
                        last_was_comma = true;
                    } else if (token.type != .whitespace) {
                        last_was_comma = false;
                    }

                    // Check for trailing comma before FROM
                    if (std.mem.eql(u8, upper_text, "FROM") and last_significant_token != null) {
                        if (std.mem.eql(u8, last_significant_token.?.text, ",")) {
                            try self.addError(last_significant_token.?, "Trailing comma before FROM");
                        }
                    }

                    // Check for trailing comma before closing paren
                    if (std.mem.eql(u8, token.text, ")") and last_significant_token != null) {
                        if (std.mem.eql(u8, last_significant_token.?.text, ",")) {
                            try self.addError(last_significant_token.?, "Trailing comma before )");
                        }
                    }

                    // Check for missing comma between identifiers in SELECT
                    if (in_select and !has_from) {
                        if ((token.type == .identifier or token.type == .function) and last_significant_token != null) {
                            const last_type = last_significant_token.?.type;
                            if (last_type == .identifier or last_type == .number or last_type == .string) {
                                // Check if there's a closing paren between them
                                if (!std.mem.eql(u8, last_significant_token.?.text, ")") and
                                    !std.mem.eql(u8, last_significant_token.?.text, "*"))
                                {
                                    try self.addError(token, "Missing comma between expressions");
                                }
                            }
                        }
                    }

                    // Check for comparison operators without operands
                    if (token.type == .operator) {
                        const op_text = token.text;
                        if (std.mem.eql(u8, op_text, "=") or
                            std.mem.eql(u8, op_text, "<>") or
                            std.mem.eql(u8, op_text, "!=") or
                            std.mem.eql(u8, op_text, "<") or
                            std.mem.eql(u8, op_text, ">") or
                            std.mem.eql(u8, op_text, "<=") or
                            std.mem.eql(u8, op_text, ">="))
                        {
                            expecting_value = true;
                        }
                    }

                    // Check for LIKE without pattern
                    if (std.mem.eql(u8, upper_text, "LIKE") or std.mem.eql(u8, upper_text, "ILIKE")) {
                        expecting_value = true;
                    }

                    // Validate JOIN has ON clause nearby (simplified check)
                    if (std.mem.eql(u8, upper_text, "JOIN") and last_significant_token != null) {
                        const last_upper = blk: {
                            var buf: [128]u8 = undefined;
                            const l = @min(last_significant_token.?.text.len, 128);
                            for (last_significant_token.?.text[0..l], 0..) |c, i| {
                                buf[i] = std.ascii.toUpper(c);
                            }
                            break :blk buf[0..l];
                        };
                        // Natural join doesn't need ON
                        if (!std.mem.eql(u8, last_upper, "NATURAL") and
                            !std.mem.eql(u8, last_upper, "CROSS"))
                        {
                            // Mark that we're in a join, ON should follow
                        }
                    }

                    last_significant_token = token;
                }
                token_iter = token_node.next;
            }
            line_iter = line.next;
        }

        // Check for unclosed parentheses
        if (paren_count != 0 and last_significant_token != null) {
            const msg = if (paren_count > 0) "Unclosed parenthesis" else "Extra closing parenthesis";
            try self.addError(last_significant_token.?, msg);
        }

        // Rebuild coalesced spans after validation
        try self.buildCoalescedSpans();
    }

    fn addError(self: *SQLHighlighter, token: Token, message: []const u8) !void {
        try self.errors.put(token.line + token.column, .{
            .line = token.line,
            .column = token.column,
            .message = message,
        });
    }

    fn copy(highlighter: *SQLHighlighter) void {
        Vapor.Clipboard.copy(highlighter.local_copy_code);
        highlighter.show_cpy_btn = true;
        // Named per editor, so copying in another one does not cancel this reset.
        Vapor.timeout(Vapor.fmtln("copy_btn_sql_editor_{x}", .{@intFromPtr(highlighter)}), 500, toggleIcon, .{highlighter});
    }

    fn toggleIcon(highlighter: *SQLHighlighter) void {
        highlighter.show_cpy_btn = false;
        Vapor.cycle();
    }

    pub fn renderErrors(highlighter: *SQLHighlighter) !void {
        if (highlighter.errors.count() > 0) {
            List()
                .width(.percent(100))
                .height(.percent(100))
                .padding(.all(0))
                .listStyle(.none)
                .direction(.column)
                .children({
                var itr = highlighter.errors.iterator();
                while (itr.next()) |err| {
                    ListItem()
                        .height(.px(64))
                        .width(.percent(100))
                        .background(.hex("#CE1720"))
                        .padding(.all(4))
                        .layout(.left_center)
                        .spacing(8)
                        .children({
                        Box()
                            .padding(.all(8))
                            .layout(.center)
                            .background(.transparentize(.black, 0.2))
                            .children({
                            Vapor.Svg(.{ .svg = svg_bug }).style(&.{
                                .size = .{ .height = .px(16), .width = .px(16) },
                                .visual = .{ .fill = .white },
                            }).end();
                        });

                        Vapor.Stack().children({
                            Text(err.value_ptr.message).style(&.{
                                .visual = .{
                                    .font_size = 15,
                                    .font_weight = 500,
                                    .text_color = .white,
                                    .font_style = .italic,
                                },
                            }).end();
                            Text(Vapor.fmtln("Column {d}, Line: {d}", .{ err.value_ptr.column, err.value_ptr.line })).style(&.{
                                .visual = .{
                                    .font_size = 15,
                                    .font_weight = 500,
                                    .text_color = .white,
                                },
                            }).end();
                        });
                    });
                }
            });
        }
    }

    pub fn render(highlighter: *SQLHighlighter) !void {
        Box().style(&.{
            .position = .relative,
            .direction = .column,
            .layout = .{ .x = .start, .y = .start },
        }).children({
            if (highlighter.show_toolbar) {
                highlighter.renderToolbar();
            }

            Box().style(&.{
                .direction = .column,
                .layout = .{ .x = .start, .y = .start },
                .padding = .all(12),
            }).children({
                Code(&.{ .size = .{ .width = .percent(100), .height = .percent(100) } })({
                    try highlighter.renderOptimized();
                });
            });
        });
    }

    fn renderToolbar(highlighter: *SQLHighlighter) void {
        Box().style(&.{
            .layout = .right_center,
            .size = .w(.percent(100)),
            .padding = .xy(8, 6),
        }).children({
            Box().style(&.{
                .size = .w(.px(72)),
                .layout = .x_even_center,
            }).children({
                CtxButton(copy, .{highlighter})
                    .ariaLabel("copy-sql-button")
                    .style(&.{
                        .position = .relative,
                        .size = .squarePx(22),
                        .transition = .{ .duration = 100 },
                        .visual = .{
                            .border = .{ .radius = .all(4) },
                            .background = .transparent,
                            .text_color = .palette(.disabled),
                            .cursor = .pointer,
                        },
                        .interactive = .{
                            .hover = .{ .text_color = .white },
                        },
                        .layout = .center,
                    }).children({
                    if (highlighter.show_cpy_btn) {
                        Icon(.check).style(&.{
                            .visual = .{ .font_size = 16 },
                        }).end();
                    } else {
                        Icon(.clipboard).style(&.{
                            .visual = .{ .font_size = 16 },
                        }).end();
                    }
                });
            });
        });
    }

    pub fn renderOptimized(highlighter: *SQLHighlighter) !void {
        const coalesced = highlighter.coalesced_lines orelse return;

        for (coalesced, 0..) |line_spans, line_idx| {
            var is_added: bool = false;
            var is_removed: bool = false;
            if (line_spans.len > 0) {
                is_added = line_spans[0].is_added;
                is_removed = line_spans[0].is_removed;
            }
            Box().style(&.{
                .size = .hw(.px(22.5), .percent(100)),
                .layout = .left_center,
                .visual = .{ .background = if (is_added) .palette(.code_is_added_color) else if (is_removed) .hex("#FF0000") else .transparent },
            }).children({
                // Line number
                Vapor.Number(line_idx + 1)
                    .font(14, 600, .palette(.disabled))
                    .fontFamily("DM Mono, monospace")
                    .width(.px(24))
                    .end();

                // Line content - ONE box containing coalesced spans
                Box().style(&.{
                    .size = .h(.px(22.5)),
                    .visual = .{ .white_space = .pre },
                    .layout = .left_center,
                    .padding = .{ .left = 12 },
                    .font_family = "DM Mono, monospace",
                }).children({
                    // Render each coalesced span
                    for (line_spans) |span| {
                        highlighter.renderSpan(span);
                    }
                });
            });
        }
    }

    fn renderSpan(highlighter: *SQLHighlighter, span: CoalescedSpan) void {
        _ = highlighter;

        const text_decoration: ?Vapor.Types.TextDecoration = if (span.has_error)
            .{ .type = .underline, .style = .wavy, .color = .palette(.danger) }
        else
            null;

        const font_size: u8 = if (Vapor.isMobile()) 16 else 15;

        // Mapping categories to the colors defined in your requirement
        const color: Vapor.Types.Color = switch (span.category) {
            .keyword => .hex("#82AAFF"), // SQL keywords in blue
            .function => .hex("#C792EA"), // Functions in purple
            .data_type => .hex("#FFCB6B"), // Data types in yellow/orange
            .string => .hex("#C3E88D"), // Strings in green
            .number => .hex("#F78C6C"), // Numbers in orange
            .comment => .hex("#546E7A"), // Comments in gray
            .parameter => .hex("#89DDFF"), // Parameters in cyan
            .operator => .hex("#89DDFF"), // Operators in cyan

            // .data_type => .palette(.code_text_color), // Identifiers in default
            // .function => .palette(.code_function_color),
            // .string => .palette(.code_string_color),
            // .number => .palette(.code_text_color),
            // .comment => .palette(.code_comment_color),
            // .keyword => .palette(.code_tint_color),
            // // .default => .palette(.code_text_color),
            else => .hex("#EEFFFF"),
        };
        // const color: Vapor.Types.Color = switch (span.category) {
        //     .keyword => .hex("#C2FE0A"), // Cyberpunk green for keywords
        //     .function => .hex("#FF006E"), // Hot magenta for functions
        //     .data_type => .hex("#FFBE0B"), // Warning yellow for types
        //     .string => .hex("#C3E88D"), // Electric purple for strings
        //     .number => .hex("#FB5607"), // Brutal orange for numbers
        //     .comment => .hex("#6C757D"), // Muted gray for comments
        //     .parameter => .hex("#00F5FF"), // Neon cyan for parameters
        //     .operator => .hex("#FFFFFF"), // Stark white for operators
        //     .default => .palette(.code_text_color), // Default
        //     else => .hex("#E0E0E0"),
        // };

        if (span.has_error) {
            Tooltip.create(.{ .title = "Error" })
                .Trigger(ErrorText, .{ span.text, font_size, color, text_decoration })
                .end();
        } else {
            Text(span.text)
                .unmanaged()
                .style(&.{
                    .font_family = "DM Mono, monospace",
                    .visual = .{
                        .font_size = font_size,
                        .font_weight = 400,
                        .text_color = color,
                        .text_decoration = text_decoration,
                    },
                }).end();
        }
    }
};

fn ErrorText(text: []const u8, font_size: u8, color: Vapor.Types.Color, text_decoration: ?Vapor.Types.TextDecoration) void {
    Text(text)
        .unmanaged()
        .style(&.{
            .font_family = "DM Mono, monospace",
            .visual = .{
                .font_size = font_size,
                .font_weight = 400,
                .text_color = color,
                .text_decoration = text_decoration,
            },
        }).end();
}

// ============================================================================
// Helper Functions
// ============================================================================

fn isClauseKeyword(text: []const u8) bool {
    for (clause_keywords) |kw| {
        if (std.mem.eql(u8, text, kw)) return true;
    }
    return false;
}

fn isSQLFunction(text: []const u8) bool {
    for (sql_functions) |fn_name| {
        if (std.mem.eql(u8, text, fn_name)) return true;
    }
    return false;
}

fn isDataType(text: []const u8) bool {
    for (data_types) |dt| {
        if (std.mem.eql(u8, text, dt)) return true;
    }
    return false;
}

fn isWhitespace(char: u8) bool {
    return char == ' ' or char == '\t' or char == '\r' or char == '\n';
}

pub inline fn Code(style: *const Vapor.Types.Style) fn (void) void {
    const elem_decl = Vapor.ElementDecl{
        .state_type = .static,
        .elem_type = .Code,
        .style = style,
    };
    _ = Vapor.LifeCycle.open(elem_decl);
    Vapor.LifeCycle.configure(elem_decl);
    return Vapor.LifeCycle.close;
}

// ============================================================================
// Tests
// ============================================================================

test "tokenize simple SELECT" {
    const source = "SELECT id, name FROM users WHERE active = true;";

    var tokenizer = Tokenizer.init(source);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var tokens = std.array_list.Managed(Token).init(arena.allocator());
    defer tokens.deinit();

    while (tokenizer.next()) |token| {
        try tokens.append(token);
    }

    try std.testing.expect(tokens.items.len > 0);
    try std.testing.expectEqualStrings("SELECT", tokens.items[0].text);
    try std.testing.expectEqual(TokenType.clause_keyword, tokens.items[0].type);
}

test "tokenize SQL comment" {
    const source = "-- This is a comment\nSELECT 1;";

    var tokenizer = Tokenizer.init(source);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var tokens = std.array_list.Managed(Token).init(arena.allocator());
    defer tokens.deinit();

    while (tokenizer.next()) |token| {
        try tokens.append(token);
    }

    try std.testing.expect(tokens.items.len > 0);
    try std.testing.expectEqual(TokenType.comment, tokens.items[0].type);
}

test "parse and validate SQL" {
    const source =
        \\SELECT id, name, email
        \\FROM users
        \\WHERE active = true
        \\ORDER BY name;
    ;

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var highlighter = SQLHighlighter.init(arena.allocator());
    defer highlighter.deinit();
    try highlighter.parse(source);
    try highlighter.validateSQL();

    // Should have no errors for valid SQL
    try std.testing.expect(highlighter.errors.count() == 0);
}

test "validate SQL with errors" {
    const source = "SELECT id,, name FROM users";

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var highlighter = SQLHighlighter.init(arena.allocator());
    defer highlighter.deinit();
    try highlighter.parse(source);
    try highlighter.validateSQL();

    // Should have error for double comma
    try std.testing.expect(highlighter.errors.count() > 0);
}
