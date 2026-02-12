const std = @import("std");
const Vapor = @import("vapor");

const Opaque = @import("../../components/Opaque.zig");
const Icon = Vapor.Icon;
const Box = Vapor.Box;
const Stack = Vapor.Stack;
const Text = Vapor.Text;
const TextFmt = Vapor.TextFmt;
const Field = Opaque.Field;
const Tabs = Opaque.Tabs;

const ErrorStore = @import("ErrorStore.zig");
const Theme = @import("../acorn/Overview.zig").Theme;

// ── State ────────────────────────────────────────────────────────────

var sidebar_tab: usize = 0;

// ── Field Component ──────────────────────────────────────────────────

fn FieldComp(field: *Field) Vapor.Builder(.pure) {
    const is_focused = field.is_focused;
    return Stack()
        .width(.percent(100))
        .spacing(8)
        .pos(.relative)
        .height(.px(32))
        .border(.sharp(.all(1), if (is_focused) .palette(.tint) else .palette(.border_color_light)))
        .background(field.background);
}

// ── Filter Actions ──────────────────────────────────────────────────

fn onSearch(evt: *Vapor.Event) void {
    ErrorStore.filter_search = evt.text();
}

fn filterAll() void {
    ErrorStore.filter_severity = null;
    ErrorStore.filter_resolved = false;
}

fn filterFatal() void {
    ErrorStore.filter_severity = .fatal;
    ErrorStore.filter_resolved = null;
}

fn filterErrors() void {
    ErrorStore.filter_severity = .error_;
    ErrorStore.filter_resolved = null;
}

fn filterWarnings() void {
    ErrorStore.filter_severity = .warning;
    ErrorStore.filter_resolved = null;
}

fn filterResolved() void {
    ErrorStore.filter_severity = null;
    ErrorStore.filter_resolved = true;
}

// ── Helpers ──────────────────────────────────────────────────────────

fn timeAgo(ts: i64) []const u8 {
    const now = std.time.milliTimestamp();
    const diff = now - ts;

    if (diff < 60_000) return "just now";
    if (diff < 3_600_000) {
        const mins = @divFloor(diff, 60_000);
        return Vapor.fmtArena("{d}m ago", .{mins}, .frame);
    }
    if (diff < 86_400_000) {
        const hours = @divFloor(diff, 3_600_000);
        return Vapor.fmtArena("{d}h ago", .{hours}, .frame);
    }
    const days = @divFloor(diff, 86_400_000);
    return Vapor.fmtArena("{d}d ago", .{days}, .frame);
}

fn formatCount(n: u32) []const u8 {
    if (n >= 1000) {
        const k = @as(f32, @floatFromInt(n)) / 1000.0;
        return Vapor.fmtArena("{d:.1}k", .{k}, .frame);
    }
    return Vapor.fmtArena("{d}", .{n}, .frame);
}

// ── Severity Badge ──────────────────────────────────────────────────

fn SeverityBadge(severity: ErrorStore.Severity) void {
    Box()
        .padding(.xy(6, 2))
        .background(.{ .color = severity.color() })
        .radius(.all(3))
        .children({
        Text(severity.label())
            .font(10, 600, .hex("#ffffff"))
            .fontFamily("IBM Plex Mono,monospace")
            .end();
    });
}

// ── Error Row ───────────────────────────────────────────────────────

fn selectError(err: *ErrorStore.ErrorEvent) void {
    ErrorStore.selectError(err);
}

fn ErrorRow(err: *ErrorStore.ErrorEvent) void {
    const is_selected = if (ErrorStore.selected_error) |sel|
        std.mem.eql(u8, sel.id, err.id)
    else
        false;

    const has_request = ErrorStore.hasReplayableRequest(err);

    Vapor.ButtonCtx(selectError, .{err})
        .width(.expand)
        .border(.sharp(
            .all(1),
            if (is_selected) .palette(.tint) else .palette(.border_color_light),
        ))
        .background(if (is_selected) .transparentize(.palette(.tint), 0.9) else .transparent)
        .padding(.all(12))
        .pointer()
        .textColor(.palette(.text_color))
        .hover(.{
            .background = .transparentize(.palette(.tint), 0.85),
        })
        .children({

        // Row content
        Stack()
            .width(.percent(100))
            .spacing(6)
            .children({

            // Top: severity + title
            Box()
                .width(.percent(100))
                .layout(.left_center)
                .spacing(8)
                .children({
                SeverityBadge(err.severity);
                if (has_request) {
                    Box()
                        .padding(.xy(4, 2))
                        .border(.simple(.hex("#8b5cf6")))
                        .radius(.all(3))
                        .children({
                        Icon(.arrow_repeat)
                            .font(10, 300, .hex("#8b5cf6"))
                            .end();
                    });
                }
                if (err.resolved) {
                    Box()
                        .padding(.xy(4, 2))
                        .background(.hex("#10b981"))
                        .radius(.all(3))
                        .children({
                        Text("✓")
                            .font(10, 600, .hex("#ffffff"))
                            .end();
                    });
                }
            });

            // Title
            Text(err.title)
                .font(13, 400, .palette(.text_color))
                .fontFamily("IBM Plex Mono,monospace")
                .end();

            // Route
            if (err.route.len > 0) {
                Text(err.route)
                    .font(11, 300, .palette(.text_color))
                    .fontFamily("IBM Plex Mono,monospace")
                    .end();
            }

            // Bottom: occurrences + time
            Box()
                .width(.percent(100))
                .layout(.x_between_center)
                .children({
                Box()
                    .layout(.left_center)
                    .spacing(4)
                    .children({
                    Icon(.graph_up)
                        .font(10, 300, .palette(.text_color))
                        .end();
                    TextFmt("{s} events", .{formatCount(err.occurrence_count)})
                        .font(11, 300, .palette(.text_color))
                        .end();
                });
                Text(timeAgo(err.last_seen))
                    .font(11, 300, .palette(.text_color))
                    .end();
            });
        });
    });
}

// ── Filter Buttons ──────────────────────────────────────────────────

fn FilterButton(comptime label: []const u8, comptime action: fn () void, active: bool) void {
    Vapor.ButtonCtx(action, .{})
        .padding(.xy(8, 4))
        .pointer()
        .background(if (active) .palette(.tint) else .transparent)
        .textColor(if (active) .palette(.background) else .palette(.text_color))
        .border(.simple(if (active) .palette(.tint) else .palette(.border_color_light)))
        .radius(.all(3))
        .hover(.{ .background = .palette(.tint), .text_color = .palette(.background) })
        .children({
        Text(label)
            .font(11, 300, null)
            .fontFamily("IBM Plex Mono,monospace")
            .end();
    });
}

// ── Render ───────────────────────────────────────────────────────────

pub fn render() void {
    const filtered = ErrorStore.filteredItems();

    Stack()
        .width(.percent(28))
        .height(.percent(100))
        .border(.right(1, .palette(.border_color_light)))
        .children({

        // Header
        Box()
            .width(.percent(100))
            .layout(.x_between_center)
            .height(.px(48))
            .border(.bottom(1, .palette(.border_color_light)))
            .padding(.horizontal(12))
            .children({
            Box()
                .layout(.left_center)
                .spacing(8)
                .items(.{
                Vapor.Graphic(.{ .src = "/assets/ant.svg" })
                    .layout(.center)
                    .fill(.palette(.text_color))
                    .size(.px(20)),

                Text("Errors")
                    .font(20, 200, .palette(.text_color)),

                // Count badge
                TextFmt("{d}", .{ErrorStore.unresolvedCount()})
                    .font(20, 100, .palette(.danger)),
            });
        });

        // Search
        Box()
            .width(.percent(100))
            .padding(.all(8))
            .border(.bottom(1, .palette(.border_color_light)))
            .children({
            Field.create(.{
                .label = "Search errors...",
                .value = .{ .string = &ErrorStore.filter_search },
                .on_change = onSearch,
            }).Component(FieldComp);
        });

        // Filter bar
        Box()
            .width(.percent(100))
            .padding(.xy(8, 6))
            .spacing(4)
            .wrap(.wrap)
            .border(.bottom(1, .palette(.border_color_light)))
            .children({
            const no_sev = ErrorStore.filter_severity == null;
            const no_res = ErrorStore.filter_resolved == null or !(ErrorStore.filter_resolved orelse false);
            FilterButton("All", filterAll, no_sev and no_res);
            FilterButton("Fatal", filterFatal, ErrorStore.filter_severity == .fatal);
            FilterButton("Error", filterErrors, ErrorStore.filter_severity == .error_);
            FilterButton("Warn", filterWarnings, ErrorStore.filter_severity == .warning);
            FilterButton("Resolved", filterResolved, ErrorStore.filter_resolved orelse false);
        });

        // Error list
        if (filtered.len == 0) {
            Box()
                .width(.expand)
                .height(.expand)
                .layout(.center)
                .children({
                Stack()
                    .layout(.center)
                    .spacing(8)
                    .children({
                    Icon(.check_circle)
                        .font(32, 300, .hex("#10b981"))
                        .end();
                    Text("No errors found")
                        .font(14, 300, .palette(.text_color))
                        .end();
                });
            });
        } else {
            Stack()
                .width(.expand)
                .height(.expand)
                .padding(.all(4))
                .spacing(4)
                .scroll(.scroll_y())
                .children({
                for (filtered) |*err| {
                    ErrorRow(err);
                }
            });
        }
    });
}
