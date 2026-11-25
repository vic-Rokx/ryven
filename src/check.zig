//! Compile-only gate: `zig build check` references every public declaration
//! of every route, so the compiler type-checks code no page reaches yet.
//! Zig only compiles what is used, so a route whose init is commented out
//! in main.zig would otherwise rot unnoticed. Add new route files below.

const std = @import("std");

const files = .{
    @import("routes/Page.zig"),
    @import("routes/acorn/Advisors.zig"),
    @import("routes/acorn/BoundedArray.zig"),
    @import("routes/acorn/ChartPanel.zig"),
    @import("routes/acorn/Shell.zig"),
    @import("routes/acorn/Database.zig"),
    @import("routes/acorn/DeSe_rializer.zig"),
    @import("routes/acorn/HistoryPanel.zig"),
    @import("routes/acorn/JsonEditor.zig"),
    @import("routes/acorn/Overview.zig"),
    @import("routes/acorn/Queries.zig"),
    @import("routes/acorn/Sessions.zig"),
    @import("routes/acorn/Roles.zig"),
    @import("routes/acorn/Wal.zig"),
    @import("routes/acorn/Extensions.zig"),
    @import("routes/router/Router.zig"),
    @import("routes/acorn/QueryStore.zig"),
    @import("routes/acorn/ResultStore.zig"),
    @import("routes/acorn/SQLEditor.zig"),
    @import("routes/acorn/SchemaPanel.zig"),
    @import("routes/acorn/Sidebar.zig"),
    @import("routes/acorn/SqlPanel.zig"),
    @import("routes/acorn/Sqleditorpage.zig"),
    @import("routes/acorn/sql_autocomplete.zig"),
    @import("routes/acorn/json_syntax_highlighter.zig"),
    @import("routes/acorn/sql_syntax_highlighter.zig"),
    @import("routes/auth/callback/Page.zig"),
    @import("routes/auth/login/Page.zig"),
    @import("routes/backend.zig"),
    @import("routes/error/ErrorDashboard.zig"),
    @import("routes/error/ErrorDetailPanel.zig"),
    @import("routes/error/ErrorListPanel.zig"),
    @import("routes/error/ErrorStore.zig"),
    @import("routes/error/ReplayStore.zig"),
};

/// References every public declaration of `T`, recursing into the route
/// files' own container types. Generic functions are only named.
fn refAll(comptime T: type, comptime depth: usize) void {
    if (depth == 0) return;
    @setEvalBranchQuota(200_000);
    inline for (comptime std.meta.declarations(T)) |decl| {
        const Value = @TypeOf(@field(T, decl.name));
        if (Value == type) {
            const Decl = @field(T, decl.name);
            switch (@typeInfo(Decl)) {
                .@"struct", .@"enum", .@"union", .@"opaque" => {
                    if (comptime std.mem.startsWith(u8, @typeName(Decl), "routes.")) refAll(Decl, depth - 1);
                },
                else => {},
            }
            continue;
        }
        switch (@typeInfo(Value)) {
            .@"fn" => |info| {
                if (info.is_generic or info.is_var_args) {
                    _ = @field(T, decl.name);
                } else {
                    _ = &@field(T, decl.name);
                }
            },
            else => _ = @field(T, decl.name),
        }
    }
}

export fn __ryven_check() void {
    inline for (files) |file| refAll(file, 4);
}
