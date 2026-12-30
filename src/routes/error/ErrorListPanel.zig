const std = @import("std");
const Vapor = @import("vapor");

const Opaque = @import("opaque-ui");
const Icon = Vapor.Icon;
const Box = Vapor.Box;
const Stack = Vapor.Stack;
const Text = Vapor.Text;
const TextFmt = Vapor.TextFmt;
const Field = Opaque.Field;
const Tabs = Opaque.Tabs;

const ErrorStore = @import("ErrorStore.zig");
const ErrorDetailPanel = @import("ErrorDetailPanel.zig");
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

fn filter(tabs: *Tabs) void {
    const name = tabs.active_tab orelse return;
    if (std.mem.eql(u8, name, "All")) {
        ErrorStore.filter_severity = null;
        ErrorStore.filter_resolved = null;
    } else if (std.mem.eql(u8, name, "Fatal")) {
        ErrorStore.filter_severity = .fatal;
        ErrorStore.filter_resolved = null;
    } else if (std.mem.eql(u8, name, "Error")) {
        ErrorStore.filter_severity = .error_;
        ErrorStore.filter_resolved = null;
    } else if (std.mem.eql(u8, name, "Warn")) {
        ErrorStore.filter_severity = .warning;
        ErrorStore.filter_resolved = null;
    } else if (std.mem.eql(u8, name, "Resolved")) {
        ErrorStore.filter_severity = null;
        ErrorStore.filter_resolved = true;
    }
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
    const now = Vapor.Kit.milliTimestamp();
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

pub fn SeverityBadge(severity: ErrorStore.Severity) Vapor.Builder(.pure) {
    return Text(severity.label())
        .font(12, 300, severity.color());
}

// ── Error Row ───────────────────────────────────────────────────────

fn selectError(err: *ErrorStore.ErrorEvent) void {
    ErrorDetailPanel.stopConfirming();
    ErrorStore.selectError(err);
    ErrorStore.phone_detail = true;
}

fn ErrorRow(err: *ErrorStore.ErrorEvent) void {
    const is_selected = if (ErrorStore.selected_error) |sel|
        std.mem.eql(u8, sel.id, err.id)
    else
        false;

    const has_request = ErrorStore.hasReplayableRequest(err);

    Vapor.Button(selectError, .{err})
        .layout(.left_center)
        .width(.expand)
        .border(.sharp(
            .all(1),
            if (is_selected) .palette(.text_color) else .palette(.border_color_light),
        ))
        .padding(.all(12))
        .pointer()
        .pos(.relative)
        // .background(if (is_selected) .palette(.text_color) else .transparent)
        // .textColor(if (is_selected) .white else .palette(.text_color))
        .children({

        // Row content
        Stack()
            .width(.percent(100))
            .spacing(6)
            .layout(.left_center)
            .children({

            // Top: severity + title
            Box()
                .width(.percent(100))
                .layout(.left_center)
                .spacing(8)
                .children({
                SeverityBadge(err.severity).end();
                if (err.status == .regressed) Text("regressed")
                    .fontFamily("IBM Plex Mono,monospace")
                    .font(10, 500, .palette(.danger))
                    .textTransform(.uppercase)
                    .letterSpacing(0.60)
                    .end();
                if (has_request) {
                    Box()
                        .padding(.xy(4, 2))
                        .children({
                        Icon(.arrow_repeat)
                            .fontSize(10)
                            .end();
                    });
                }
                if (err.resolved) {
                    Box()
                        .padding(.xy(4, 2))
                        .children({
                        Icon(.check2_all)
                            .fontSize(10)
                            .end();
                    });
                }
            });

            // Title
            Text(err.title)
                .fontSize(13)
                .fontFamily("IBM Plex Mono,monospace")
                .end();

            // Route
            if (err.route.len > 0) {
                Text(err.route)
                    .fontSize(11)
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
                        .fontSize(10)
                        .end();
                    TextFmt("{s} event{s}", .{ formatCount(err.occurrence_count), if (err.occurrence_count == 1) "" else "s" })
                        .fontSize(11)
                        .end();
                });
                // When it began, and when it was last seen.
                TextFmt("first {s} · last {s}", .{ timeAgo(err.first_seen), timeAgo(err.last_seen) })
                    .fontSize(11)
                    .end();
            });
        });
        const border_tl: Vapor.Types.Border = if (!is_selected) .sharp(.{ .bottom = 1, .right = 1 }, .palette(.border_color_light)) else .sharp(.{ .top = 1, .left = 1 }, .palette(.tint));
        const border_tl_pos: Vapor.Types.Position = if (!is_selected) .tl(.px(-6), .px(-6), .absolute) else .tl(.px(-2), .px(-2), .absolute);
        Box()
            .pos(border_tl_pos)
            .width(.px(6))
            .height(.px(6))
            .border(border_tl)
            .children({});

        const border_tr: Vapor.Types.Border = if (!is_selected) .sharp(.{ .bottom = 1, .left = 1 }, .palette(.border_color_light)) else .sharp(.{ .top = 1, .right = 1 }, .palette(.tint));
        const border_tr_pos: Vapor.Types.Position = if (!is_selected) .tr(.px(-6), .px(-6), .absolute) else .tr(.px(-2), .px(-2), .absolute);

        Box()
            .pos(border_tr_pos)
            .width(.px(6))
            .height(.px(6))
            .border(border_tr)
            .children({});

        const border_bl: Vapor.Types.Border = if (!is_selected) .sharp(.{ .top = 1, .right = 1 }, .palette(.border_color_light)) else .sharp(.{ .bottom = 1, .left = 1 }, .palette(.tint));
        const border_bl_pos: Vapor.Types.Position = if (!is_selected) .bl(.px(-6), .px(-6), .absolute) else .bl(.px(-2), .px(-2), .absolute);

        Box()
            .pos(border_bl_pos)
            .width(.px(6))
            .height(.px(6))
            .border(border_bl)
            .children({});

        const border_br: Vapor.Types.Border = if (!is_selected) .sharp(.{ .top = 1, .left = 1 }, .palette(.border_color_light)) else .sharp(.{ .bottom = 1, .right = 1 }, .palette(.tint));
        const border_br_pos: Vapor.Types.Position = if (!is_selected) .br(.px(-6), .px(-6), .absolute) else .br(.px(-2), .px(-2), .absolute);

        Box()
            .pos(border_br_pos)
            .width(.px(6))
            .height(.px(6))
            .border(border_br)
            .children({});
    });
}

// ── Filter Buttons ──────────────────────────────────────────────────

fn FilterTab(_: *Tabs, label: []const u8, active: bool) void {
    Vapor.TextFmt("[{s}]", .{Vapor.utils.toLowerCase(label, .frame)})
        .pointer()
        .fontFamily("IBM Plex Sans,monospace")
        .font(16, 300, if (active) Theme.text else Theme.text_secondary)
        .end();
}

fn FilterButton(comptime label: []const u8, comptime action: fn () void, active: bool) void {
    Vapor.Button(action, .{})
        .padding(.xy(8, 4))
        .pointer()
        .background(if (active) .palette(.tint) else .transparent)
        .textColor(if (active) .palette(.background) else .palette(.text_color))
        .border(.thin(if (active) .palette(.tint) else .palette(.border_color_light)))
        .hover(.{ .background = .palette(.tint), .text_color = .palette(.background) })
        .children({
        Text(label).font(11, 300, null).end();
    });
}

// ── Render ───────────────────────────────────────────────────────────

pub fn render() void {
    const filtered = ErrorStore.filteredItems();

    Stack()
        .width(.percent(28))
        // A phone shows the list alone, or the detail alone.
        .responsive(.mobile, .{
            .size = .w(.percent(100)),
            .flex_type = if (ErrorStore.phone_detail) .hidden else null,
        })
        .height(.percent(100))
        .border(.right(1, .palette(.border_color_light)))
        .children({

        // Header
        Stack()
            .width(.percent(100))
            .layout(.left_center)
            .height(.px(114))
            .spacing(16)
            .border(.bottom(1, .palette(.border_color_light)))
            .padding(.horizontal(12))
            .children({
            Box()
                .layout(.left_center)
                .spacing(8)
                .items(.{
                Text("Errors")
                    .font(20, 200, .palette(.text_color)),

                // Count badge
                TextFmt("{d}", .{ErrorStore.unresolvedCount()})
                    .font(20, 100, .palette(.danger)),
            });
            // Search
            Box()
                .width(.percent(100))
                .children({
                Field.create(.{
                    .label = "Search errors...",
                    .value = .{ .string = &ErrorStore.filter_search },
                    .on_change = onSearch,
                }).Component(FieldComp);
            });
        });

        // Filter bar
        Box()
            .width(.percent(100))
            .padding(.xy(16, 8))
            .spacing(4)
            .wrap(.wrap)
            .border(.bottom(1, .palette(.border_color_light)))
            .layout(.center)
            .children({
            _ = Tabs.create("error-filter-tabs", &.{ "All", "Fatal", "Error", "Warn", "Resolved" })
                .onClick(filter)
                .Trigger(FilterTab);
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
                    // Empty because it failed, or is still loading, is not
                    // "no errors".
                    if (ErrorStore.fetch_error) |message| {
                        Icon(.exclamation_triangle)
                            .font(32, 300, .palette(.danger))
                            .end();
                        Text(message)
                            .font(14, 300, .palette(.text_color))
                            .end();
                    } else if (ErrorStore.loading) {
                        Text("Loading…")
                            .font(14, 300, .palette(.text_color))
                            .end();
                    } else {
                        Icon(.check_circle)
                            .font(32, 300, .palette(.text_color))
                            .end();
                        Text("No errors found")
                            .font(14, 300, .palette(.text_color))
                            .end();
                    }
                });
            });
        } else {
            Stack()
                .width(.expand)
                .height(.expand)
                .padding(.all(16))
                .spacing(16)
                .scroll(.scrollY())
                .children({
                for (filtered) |*err| {
                    ErrorRow(err);
                }
            });
        }
    });
}
