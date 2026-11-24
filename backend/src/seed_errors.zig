//! Fills reverb-errors' tables with sample crash reports, so the `/errors`
//! page has something to show before an app reports anything:
//!
//!   DATABASE_URL=postgres://... zig build seed-errors
//!
//! It creates the tables if they are missing, and adds reports from the
//! last day; running it again adds them again, as more occurrences.
const std = @import("std");
const errors = @import("reverb_errors");
const pg = @import("pg_orm").pg;
const Report = errors.Report;

pub fn main(init: std.process.Init) !void {
    const url = init.environ_map.get("DATABASE_URL") orelse {
        std.log.err("set DATABASE_URL to the Postgres to fill", .{});
        return error.DatabaseUrlMissing;
    };
    const uri = std.Uri.parse(url) catch return error.InvalidDatabaseUrl;
    const pool = try pg.Pool.initUri(init.io, init.gpa, uri, .{ .size = 1 });
    defer pool.deinit();
    try errors.migrate(pool);

    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const now = std.Io.Clock.real.now(init.io).toMicroseconds();
    const hour: i64 = std.time.us_per_hour;
    for (samples, 0..) |sample, i| {
        var report = sample;
        // Spread over the last day, a few hours apart, the latest first.
        report.timestamp = now - @as(i64, @intCast(i)) * 3 * hour - hour / 2;
        const events = try arena.allocator().dupe(Report.TraceEvent, report.events);
        for (events, 0..) |*e, n| e.timestamp = report.timestamp - @as(i64, @intCast(events.len - n)) * std.time.us_per_s;
        report.events = events;
        _ = try errors.record(pool, arena.allocator(), report);
    }
    std.log.info("recorded {d} sample reports", .{samples.len});
}

const samples = [_]Report{
    .{
        .element_id = "save-draft",
        .args = "{\"draft_id\":42,\"title\":\"Launch notes\"}",
        .wasmError = .{
            .type = "RuntimeError",
            .message = "unreachable",
            .is_wasm_trap = true,
            .crash_site = .{ .function = "drafts.save", .file = "src/routes/drafts/Page.zig", .line = 118, .wasm_function_index = 841, .wasm_offset = "0xbd070", .frame_type = "wasm" },
            .user_stack = &.{
                .{ .function = "drafts.save", .file = "src/routes/drafts/Page.zig", .line = 118, .frame_type = "wasm" },
                .{ .function = "drafts.onSaveClick", .file = "src/routes/drafts/Page.zig", .line = 64, .frame_type = "wasm" },
                .{ .function = "vapor.dispatchEvent", .file = "lib/vapor/events.zig", .line = 210, .frame_type = "wasm" },
            },
        },
        .events = &.{
            .{ .timestamp = 0, .event_type = "input", .element_id = "title", .serialized_args = "{\"value\":\"Launch notes\"}" },
            .{ .timestamp = 0, .event_type = "click", .element_id = "save-draft" },
        },
        .timestamp = 0,
        .route = "/drafts",
        .environment = "production",
        .release = "1.4.0",
    },
    .{
        .wasmError = .{
            .type = "RuntimeError",
            .message = "index out of bounds: index 12, len 12",
            .is_wasm_trap = true,
            .crash_site = .{ .function = "table.renderRow", .file = "src/components/Table.zig", .line = 77, .frame_type = "wasm" },
            .user_stack = &.{
                .{ .function = "table.renderRow", .file = "src/components/Table.zig", .line = 77, .frame_type = "wasm" },
                .{ .function = "table.render", .file = "src/components/Table.zig", .line = 31, .frame_type = "wasm" },
            },
        },
        .events = &.{.{ .timestamp = 0, .event_type = "scroll", .element_id = "orders" }},
        .timestamp = 0,
        .route = "/orders",
        .environment = "production",
        .release = "1.4.0",
    },
    .{
        .element_id = "export",
        .args = "{\"format\":\"csv\"}",
        .wasmError = .{
            .type = "TypeError",
            .message = "Failed to fetch",
            .crash_site = .{ .function = "exporter.download", .file = "src/routes/reports/Export.zig", .line = 23, .frame_type = "js" },
        },
        .events = &.{.{ .timestamp = 0, .event_type = "click", .element_id = "export" }},
        .timestamp = 0,
        .route = "/reports",
        .environment = "staging",
        .release = "1.5.0-rc.1",
        .request_context = .{ .method = "GET", .url = "/api/reports/export.csv", .status_code = 502, .elapsed_ms = 30012 },
    },
    // The first one again: a second occurrence of its group.
    .{
        .element_id = "save-draft",
        .args = "{\"draft_id\":7,\"title\":\"\"}",
        .wasmError = .{
            .type = "RuntimeError",
            .message = "unreachable",
            .is_wasm_trap = true,
            .crash_site = .{ .function = "drafts.save", .file = "src/routes/drafts/Page.zig", .line = 118, .frame_type = "wasm" },
            .user_stack = &.{
                .{ .function = "drafts.save", .file = "src/routes/drafts/Page.zig", .line = 118, .frame_type = "wasm" },
                .{ .function = "drafts.onSaveClick", .file = "src/routes/drafts/Page.zig", .line = 64, .frame_type = "wasm" },
            },
        },
        .events = &.{.{ .timestamp = 0, .event_type = "click", .element_id = "save-draft" }},
        .timestamp = 0,
        .route = "/drafts",
        .environment = "production",
        .release = "1.3.2",
    },
    // The first one's crash once more, reached another way: by the
    // autosave timer, not the button.
    .{
        .wasmError = .{
            .type = "RuntimeError",
            .message = "unreachable",
            .is_wasm_trap = true,
            .crash_site = .{ .function = "drafts.save", .file = "src/routes/drafts/Page.zig", .line = 118, .frame_type = "wasm" },
            .user_stack = &.{
                .{ .function = "drafts.save", .file = "src/routes/drafts/Page.zig", .line = 118, .frame_type = "wasm" },
                .{ .function = "drafts.flushPending", .file = "src/routes/drafts/Page.zig", .line = 140, .frame_type = "wasm" },
                .{ .function = "autosave.tick", .file = "src/routes/drafts/Autosave.zig", .line = 19, .frame_type = "wasm" },
                .{ .function = "vapor.onTimer", .file = "lib/vapor/timers.zig", .line = 52, .frame_type = "wasm" },
            },
        },
        .events = &.{.{ .timestamp = 0, .event_type = "input", .element_id = "title", .serialized_args = "{\"value\":\"Launch notes v2\"}" }},
        .timestamp = 0,
        .route = "/drafts",
        .environment = "production",
        .release = "1.4.0",
    },
};
