const std = @import("std");
const Vapor = @import("vapor");

const Opaque = @import("opaque-ui");
const Icon = Vapor.Icon;
const Box = Vapor.Box;
const Stack = Vapor.Stack;
const Text = Vapor.Text;
const TextFmt = Vapor.TextFmt;
const Tabs = Opaque.Tabs;
const Button = Opaque.Button;
const Toast = Opaque.Toast;

const ErrorStore = @import("ErrorStore.zig");
const ReplayStore = @import("ReplayStore.zig");
const Theme = @import("../acorn/Overview.zig").Theme;
const mono = "IBM Plex Mono,monospace";

// ── State ────────────────────────────────────────────────────────────

var detail_tab: usize = 0;
/// The stack's filter: your code alone, or every frame.
var stack_filter: StackFilter = .yours;
const StackFilter = enum { yours, all };

// ── Actions ─────────────────────────────────────────────────────────

fn onReplay(err: *ErrorStore.ErrorEvent) void {
    ReplayStore.replayRequest(err);
}

fn onOpenInRouter(err: *ErrorStore.ErrorEvent) void {
    ReplayStore.openInRouter(err);
}

fn onResolve(err: *ErrorStore.ErrorEvent) void {
    ErrorStore.resolveError(err);
}

fn onUnresolve(err: *ErrorStore.ErrorEvent) void {
    ErrorStore.unresolveError(err);
}

fn onIgnore(err: *ErrorStore.ErrorEvent) void {
    ErrorStore.ignoreError(err);
}

/// The report whose delete button was pressed once.
var confirming: []const u8 = "";

fn isConfirming(err: *const ErrorStore.ErrorEvent) bool {
    return confirming.len > 0 and std.mem.eql(u8, confirming, err.id);
}

/// Picking a report, this one too, takes the first press back.
pub fn stopConfirming() void {
    confirming = "";
}

fn onDelete(err: *ErrorStore.ErrorEvent) void {
    if (!isConfirming(err)) {
        confirming = Vapor.persist.dupe(err.id);
        return;
    }
    confirming = "";
    ErrorStore.deleteError(err);
}

fn showFrames(filter: StackFilter) void {
    stack_filter = filter;
}

/// Puts a frame's place on the clipboard, for an editor's go-to-file.
fn copyPlace(frame: *const ErrorStore.StackFrame) void {
    const at = place(frame.*);
    Vapor.Clipboard.copy(at);
    Toast.success(.{ .title = "Copied", .description = at });
}

// ── Helpers ─────────────────────────────────────────────────────────

fn formatTimestamp(ts: i64) []const u8 {
    const dt = Vapor.DateTime.fromTimestamp(ts) catch return "unknown";
    return Vapor.fmtArena("{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}:{d:0>2}", .{
        dt.year, dt.month, dt.day, dt.hour, dt.minute, dt.second,
    }, .frame);
}

fn statusColor(code: u32) Vapor.Types.Color {
    if (code >= 200 and code < 300) return .palette(.text_color);
    if (code >= 300 and code < 400) return .palette(.tint);
    if (code >= 400) return .palette(.danger);
    return .palette(.text_color);
}

fn truncateBody(body: []const u8, max: usize) []const u8 {
    if (body.len <= max) return body;
    return body[0..max];
}

// ── Sub-components ──────────────────────────────────────────────────

const ErrorListPanel = @import("ErrorListPanel.zig");
const SeverityBadge = ErrorListPanel.SeverityBadge;

fn MethodBadge(method: ErrorStore.Method) void {
    Box()
        .padding(.xy(6, 2))
        // .background(.{ .color = method.color() })
        .radius(.all(2))
        .children({
        Text(method.label())
            .font(11, 600, method.color())
            .end();
    });
}

var copied_label: []const u8 = "";

fn copy(label_text: []const u8, value: []const u8) void {
    Vapor.Clipboard.copy(value);
    Toast.success(.{ .title = "Copied", .description = Vapor.fmtln("{s} {s}", .{ label_text, value }) });
    copied_label = label_text;
    Vapor.timeout("error_detail_copy", 500, toggleIcon, .{{}});
}

fn toggleIcon(_: void) void {
    copied_label = "";
}

fn MetadataRow(comptime label_text: []const u8, value: []const u8) void {
    if (value.len == 0) return;
    Vapor.Button(copy, .{ label_text, value })
        .border(.thin(.palette(.border_color_light)))
        .width(.percent(100))
        .layout(.x_between_center)
        .hoverBackground(.palette(.highlight_color))
        .spacing(8)
        .padding(.xy(12, 8))
        .children({
        Box()
            .layout(.left_center)
            .spacing(8)
            .items(.{
            Text(label_text)
                .font(12, 500, .palette(.tint))
                .fontFamily("IBM Plex Mono,monospace"),
            Text(value)
                .font(12, 300, .palette(.text_color))
                .fontFamily("IBM Plex Mono,monospace"),
        });
        Icon(if (std.mem.eql(u8, copied_label, label_text)) .clipboard else .copy)
            .fontSize(14)
            .end();
    });
}

fn TagBadge(tag: []const u8) void {
    Box()
        .padding(.xy(8, 4))
        .background(.palette(.tint))
        .layout(.center)
        .children({
        Text(tag)
            .textColor(.palette(.background))
            .fontSize(14)
            .fontWeight(200)
            .fontStyle(.italic)
            .end();
    });
}

// ── Stack Trace Tab ─────────────────────────────────────────────────

/// "src/routes/drafts/Page.zig:118", with the column when there is one;
/// "wasm function 412 at 0x1a3f" for a frame with no file.
fn place(frame: ErrorStore.StackFrame) []const u8 {
    if (frame.file.len > 0) {
        if (frame.column > 0) return Vapor.fmtln("{s}:{d}:{d}", .{ frame.file, frame.line, frame.column });
        if (frame.line > 0) return Vapor.fmtln("{s}:{d}", .{ frame.file, frame.line });
        return frame.file;
    }
    if (frame.wasm_function_index) |index| {
        if (frame.wasm_offset.len > 0) return Vapor.fmtln("wasm function {d} at {s}", .{ index, frame.wasm_offset });
        return Vapor.fmtln("wasm function {d}", .{index});
    }
    return "somewhere unknown";
}

/// Where it crashed, and how it got there: the crash on top, each frame
/// beneath what it was called by. Your code alone at first; a run of
/// library frames left out shows as one line, to show them.
fn renderStackTrace(err: *ErrorStore.ErrorEvent) void {
    var yours: usize = 0;
    for (err.stack_frames) |frame| {
        if (frame.is_app_code) yours += 1;
    }
    const total = err.stack_frames.len;
    Stack()
        .width(.percent(100))
        .spacing(16)
        .padding(.all(16))
        .children({
        PathToCrash(err);
        Box()
            .width(.percent(100))
            .layout(.x_between_center)
            .wrap(.wrap)
            .spacing(12)
            .children({
            Stack()
                .spacing(4)
                .children({
                Text("Stack").font(18, 300, .palette(.text_color)).end();
                Text(if (total == 0)
                    "No stack came with this report."
                else
                    Vapor.fmtln("{d} frame{s}, {d} in your code. Press one to copy its place.", .{ total, if (total == 1) "" else "s", yours }))
                    .font(13, 300, Theme.text_muted)
                    .end();
            });
            Box()
                .layout(.right_center)
                .spacing(16)
                .children({
                StackChoice(.yours, Vapor.fmtln("[yours {d}]", .{yours}));
                StackChoice(.all, Vapor.fmtln("[all {d}]", .{total}));
            });
        });
        if (!err.frames_loaded) {
            Text("Loading…").font(14, 300, Theme.text_secondary).end();
        } else if (total > 0) {
            Stack()
                .width(.percent(100))
                .border(.sharp(.{ .top = 1 }, .palette(.text_color)))
                .children({
                var hidden: usize = 0;
                for (err.stack_frames, 0..) |*frame, i| {
                    if (stack_filter == .yours and !frame.is_app_code) {
                        hidden += 1;
                        continue;
                    }
                    if (hidden > 0) LibraryGap(hidden);
                    hidden = 0;
                    FrameRow(frame, i);
                }
                if (hidden > 0) LibraryGap(hidden);
            });
        }
    });
}

/// How many of the last actions, and of your frames nearest the crash,
/// the path shows.
const path_actions = 3;
const path_frames = 4;

/// What the user did last, into your code, to the crash: one line of
/// steps, read left to right, that wraps on a narrow screen. The latest
/// report's, as the list beneath is.
fn PathToCrash(err: *ErrorStore.ErrorEvent) void {
    if (!err.frames_loaded or !err.events_loaded) return;
    const events = err.trace_events;
    const actions = events[events.len -| path_actions..];
    // Your frames, the crash site first.
    var yours: [path_frames]*const ErrorStore.StackFrame = undefined;
    var count: usize = 0;
    var more: usize = 0;
    for (err.stack_frames) |*frame| {
        if (!frame.is_app_code) continue;
        if (count < path_frames) {
            yours[count] = frame;
            count += 1;
        } else more += 1;
    }
    if (actions.len == 0 and count == 0) return;
    Stack()
        .width(.percent(100))
        .spacing(10)
        .children({
        Text("How it got here").font(13, 300, Theme.text_muted).end();
        Box()
            .width(.percent(100))
            .layout(.top_left)
            .wrap(.wrap)
            .spacing(8)
            .attribute("role", "list")
            .ariaLabel("How it got here")
            .children({
            for (actions) |event| {
                Step(
                    if (event.element_id.len > 0) Vapor.fmtln("{s} {s}", .{ event.event_type, event.element_id }) else event.event_type,
                    before(event.delta_ms),
                    .action,
                );
                StepArrow();
            }
            if (more > 0) {
                Step(Vapor.fmtln("⋯ {d} more", .{more}), "", .frame);
                StepArrow();
            }
            var i = count;
            while (i > 0) {
                i -= 1;
                const frame = yours[i];
                const at = place(frame.*);
                Step(
                    if (frame.function.len > 0) frame.function else "(anonymous)",
                    at[if (std.mem.lastIndexOfScalar(u8, at, '/')) |cut| cut + 1 else 0..],
                    .frame,
                );
                StepArrow();
            }
            Step(if (err.message.len > 0) err.message else err.title, "crashed", .crash);
        });
        Branches(err);
    });
}

/// How many frames of each way `Branches` shows before where the ways meet;
/// past these, the outermost show as "⋯".
const branch_frames = 3;

/// The ways the group's recent reports reached the crash, when there was
/// more than one, the most taken first: one line each, from where it began
/// to where the ways meet, grey. The way the path above took is marked.
fn Branches(err: *ErrorStore.ErrorEvent) void {
    const paths = err.crash_paths;
    if (!err.paths_loaded or paths.len < 2) return;
    var reports: u32 = 0;
    for (paths) |path| reports += path.count;
    // The frames nearest the crash that every way has.
    var shared: usize = 0;
    while (for (paths) |path| {
        if (shared >= path.frames.len or !samePlace(path.frames[shared], paths[0].frames[shared])) break false;
    } else true) shared += 1;
    var marked = false;
    Stack()
        .width(.percent(100))
        .spacing(6)
        .padding(.{ .top = 6 })
        .children({
        Text(Vapor.fmtln("{d} ways here, in its last {d} reports", .{ paths.len, reports }))
            .font(13, 300, Theme.text_muted)
            .end();
        Stack()
            .width(.percent(100))
            .attribute("role", "list")
            .ariaLabel("Ways here")
            .children({
            for (paths) |path| {
                const this = !marked and tookPath(err.stack_frames, path);
                if (this) marked = true;
                Branch(path, shared, this);
            }
        });
    });
}

fn Branch(path: ErrorStore.CrashPath, shared: usize, this: bool) void {
    const frames = path.frames;
    const meet = @min(shared, frames.len);
    const own = frames.len - meet;
    const shown = @min(own, branch_frames);
    Box()
        .width(.percent(100))
        .layout(.left_center)
        .spacing(12)
        .padding(.xy(0, 8))
        .border(.bottom(1, .palette(.border_color_light)))
        .attribute("role", "listitem")
        .children({
        Text(Vapor.fmtln("{d}×", .{path.count}))
            .fontFamily(mono)
            .font(13, 300, .palette(.text_color))
            .minWidth(.px(39))
            .end();
        Box()
            .layout(.left_center)
            .wrap(.wrap)
            .spacing(6)
            .width(.grow)
            .children({
            if (own > shown) BranchPart("⋯", false);
            // Its own frames, outermost first, then where the ways meet.
            var i = meet + shown;
            while (i > meet) {
                i -= 1;
                BranchPart(frameName(frames[i]), true);
                BranchArrow();
            }
            if (meet > 0) {
                BranchPart(frameName(frames[meet - 1]), false);
                if (meet > 1) BranchPart("⋯", false);
            }
        });
        if (this) Text("the latest").font(12, 300, Theme.text_muted).end();
    });
}

fn BranchPart(label: []const u8, own: bool) void {
    Text(label)
        .fontFamily(mono)
        .font(12, 300, if (own) .palette(.text_color) else Theme.text_muted)
        .end();
}

fn BranchArrow() void {
    Box()
        .attribute("aria-hidden", "true")
        .children({
        Icon(.arrow_right).font(11, 300, Theme.text_muted).end();
    });
}

fn frameName(frame: ErrorStore.PathFrame) []const u8 {
    return if (frame.function.len > 0) frame.function else "(anonymous)";
}

fn samePlace(a: ErrorStore.PathFrame, b: ErrorStore.PathFrame) bool {
    return a.line == b.line and std.mem.eql(u8, a.function, b.function) and std.mem.eql(u8, a.file, b.file);
}

/// Whether `frames`, a report's whole stack, came by `path`: the same app
/// frames, in order.
fn tookPath(frames: []const ErrorStore.StackFrame, path: ErrorStore.CrashPath) bool {
    var i: usize = 0;
    for (frames) |frame| {
        if (!frame.is_app_code) continue;
        if (i >= path.frames.len or !samePlace(path.frames[i], .{ .function = frame.function, .file = frame.file, .line = frame.line })) return false;
        i += 1;
    }
    return i == path.frames.len;
}

/// "2.0 s before", "350 ms before".
fn before(delta_ms: i32) []const u8 {
    const ms: u32 = @abs(delta_ms);
    if (ms < 1000) return Vapor.fmtln("{d} ms before", .{ms});
    return Vapor.fmtln("{d:.1} s before", .{@as(f64, @floatFromInt(ms)) / 1000});
}

const StepKind = enum { action, frame, crash };

/// A step of the path: what it is in a box, and beneath, when or where.
fn Step(label: []const u8, caption: []const u8, kind: StepKind) void {
    Stack()
        .spacing(4)
        .attribute("role", "listitem")
        .minWidth(.px(0))
        .maxWidth(.percent(100))
        .shrink(true)
        .children({
        Box()
            .height(.px(32))
            .layout(.left_center)
            .padding(.xy(10, 0))
            .background(if (kind == .crash) .palette(.danger) else .transparent)
            .border(.thin(switch (kind) {
                .action => .palette(.border_color_light),
                .frame => .palette(.text_color),
                .crash => .palette(.danger),
            }))
            .children({
            Text(label)
                .fontFamily(mono)
                .font(12, if (kind == .crash) 500 else 300, switch (kind) {
                    .action => Theme.text_muted,
                    .frame => .palette(.text_color),
                    .crash => .white,
                })
                .ellipsis(.dot)
                .end();
        });
        Text(caption)
            .fontFamily(mono)
            .font(11, 300, if (kind == .crash) .palette(.danger) else Theme.text_muted)
            .whiteSpace(.nowrap)
            .minHeight(.px(14.3))
            .end();
    });
}

fn StepArrow() void {
    Box()
        .height(.px(32))
        .layout(.center)
        .attribute("aria-hidden", "true")
        .children({
        Icon(.arrow_right).font(12, 300, Theme.text_muted).end();
    });
}

fn StackChoice(filter: StackFilter, label: []const u8) void {
    Vapor.Button(showFrames, .{filter})
        .ariaLabel(Vapor.fmtln("Show {s} frames", .{@tagName(filter)}))
        .attribute("aria-pressed", if (stack_filter == filter) "true" else "false")
        .pointer()
        .background(.transparent)
        .padding(.all(0))
        .children({
        Text(label)
            .fontFamily(mono)
            .font(15, 300, if (stack_filter == filter) .palette(.text_color) else Theme.text_secondary)
            .end();
    });
}

/// A frame: its number, its function, and its place, the file's name
/// plain and its folder faint. The crash site, frame 0, under a red bar.
fn FrameRow(frame: *const ErrorStore.StackFrame, index: usize) void {
    const at = place(frame.*);
    const cut = if (frame.file.len > 0) (std.mem.lastIndexOfScalar(u8, at, '/') orelse 0) else 0;
    const folder = if (cut > 0) at[0 .. cut + 1] else "";
    const crashed = index == 0;
    Vapor.Button(copyPlace, .{frame})
        .ariaLabel(Vapor.fmtln("Copy {s}", .{at}))
        .width(.percent(100))
        .layout(.left_center)
        .wrap(.wrap)
        .spacing(12)
        .padding(.{ .top = 10, .bottom = 10, .right = 8 })
        .pointer()
        .background(.transparent)
        .hoverBackground(.palette(.highlight_color))
        .border(.bottom(1, .palette(.border_color_light)))
        .children({
        Box()
            .width(.px(2))
            .height(.px(18))
            .background(if (crashed) .palette(.danger) else .transparent)
            .end();
        Text(Vapor.fmtln("{d}", .{index}))
            .fontFamily(mono)
            .font(12, 300, Theme.text_muted)
            .width(.px(18))
            .shrink(false)
            .end();
        Text(if (frame.function.len > 0) frame.function else "(anonymous)")
            .fontFamily(mono)
            .font(13, if (crashed) 500 else 300, if (frame.is_app_code) .palette(.text_color) else Theme.text_muted)
            .overflowWrap(.anywhere)
            .end();
        if (crashed) Text("crashed here").font(12, 300, .palette(.danger)).end();
        if (!frame.is_app_code) Text("library").font(12, 300, Theme.text_muted).end();
        Box()
            .layout(.right_center)
            .width(.growFromContent)
            .inlineStyle("text-align: right;", .{})
            .children({
            Text(folder)
                .fontFamily(mono)
                .font(12, 300, Theme.text_muted)
                .overflowWrap(.anywhere)
                .end();
            Text(at[folder.len..])
                .fontFamily(mono)
                .font(12, 400, if (frame.is_app_code) .palette(.text_color) else Theme.text_muted)
                .whiteSpace(.nowrap)
                .end();
        });
    });
}

/// A run of library frames left out, a press from shown.
fn LibraryGap(count: usize) void {
    Vapor.Button(showFrames, .{StackFilter.all})
        .ariaLabel("Show all frames")
        .width(.percent(100))
        .layout(.x_between_center)
        .padding(.{ .top = 10, .bottom = 10, .left = 14, .right = 8 })
        .pointer()
        .background(.transparent)
        .hoverBackground(.palette(.highlight_color))
        .border(.bottom(1, .palette(.border_color_light)))
        .children({
        Text(Vapor.fmtln("⋯  {d} library frame{s}", .{ count, if (count == 1) "" else "s" }))
            .fontFamily(mono)
            .font(12, 300, Theme.text_muted)
            .end();
        Text("show").font(12, 300, .palette(.text_color)).end();
    });
}

// ── Request Tab ─────────────────────────────────────────────────────

fn renderRequestTab(err: *ErrorStore.ErrorEvent) void {
    const req = err.request orelse {
        Box()
            .width(.percent(100))
            .height(.px(200))
            .layout(.center)
            .children({
            Text("No HTTP request associated with this error")
                .font(14, 300, .palette(.text_color))
                .end();
        });
        return;
    };

    Stack()
        .width(.percent(100))
        .spacing(16)
        .padding(.all(12))
        .children({

        // Action buttons
        Box()
            .width(.percent(100))
            .spacing(8)
            .wrap(.wrap)
            .children({
            // Replay button
            Button(onReplay, .{err})
                .padding(.xy(12, 6))
                .pointer()
                .background(.palette(.text_color))
                .children({
                Box()
                    .layout(.left_center)
                    .spacing(6)
                    .children({
                    Icon(.arrow_repeat)
                        .fontSize(14)
                        .textColor(.palette(.background))
                        .end();
                    Text("Replay Request")
                        .fontSize(13)
                        .textColor(.palette(.background))
                        .end();
                });
            });

            // The request, in the API tester, to change and send.
            Button(onOpenInRouter, .{err})
                .ariaLabel("Open in API Tester")
                .padding(.xy(12, 6))
                .pointer()
                .background(.transparent)
                .border(.thin(.palette(.text_color)))
                .hover(.{ .background = .palette(.text_color), .text_color = .palette(.background) })
                .children({
                Box()
                    .layout(.left_center)
                    .spacing(6)
                    .children({
                    Icon(.send).font(14, 300, null).end();
                    Text("Open in API Tester").font(13, 400, null).end();
                });
            });
        });

        // Method + URL
        Box()
            .spacing(8)
            .children({
            MethodBadge(req.method);
            Text(req.url)
                .font(13, 300, .palette(.text_color))
                .fontStyle(.italic)
                .end();
        });

        // Request details
        Box()
            .width(.percent(100))
            .border(.thin(.palette(.border_color_light)))
            .padding(.all(12))
            .spacing(16)
            .children({

            // Headers
            if (req.headers.len > 0) {
                Stack()
                    .spacing(2)
                    // .padding(.xy(0, 8))
                    .children({
                    Text("Headers")
                        .font(12, 500, .palette(.tint))
                        .fontFamily("IBM Plex Mono,monospace")
                        .end();
                    for (req.headers) |header| {
                        Box()
                            .width(.percent(100))
                            // .layout(.left_center)
                            .spacing(8)
                            .padding(.xy(0, 2))
                            .children({
                            Text(header.key)
                                .font(11, 400, .palette(.text_color))
                                .fontFamily("IBM Plex Mono,monospace")
                                .end();
                            Text(header.value)
                                .font(11, 300, .palette(.text_color))
                                .fontFamily("IBM Plex Mono,monospace")
                                .end();
                        });
                    }
                });
            }

            // Body
            if (req.body.len > 0) {
                Stack()
                    .width(.expand)
                    .spacing(4)
                    .children({
                    Text("Body")
                        .font(12, 500, .palette(.tint))
                        .fontFamily("IBM Plex Mono,monospace")
                        .end();
                    Box()
                        .width(.percent(100))
                        .background(.transparentize(.palette(.border_color_light), 0.5))
                        .padding(.all(8))
                        .radius(.all(4))
                        .children({
                        Text(req.body)
                            .font(12, 300, .palette(.text_color))
                            .fontFamily("IBM Plex Mono,monospace")
                            .end();
                    });
                });
            }
        });

        // Original response
        if (err.response) |resp| {
            Box()
                .border(.thin(.palette(.border_color_light)))
                .padding(.all(12))
                .spacing(8)
                .children({
                Box()
                    .width(.expand)
                    .layout(.x_between_center)
                    .children({
                    Box()
                        .spacing(8)
                        .items(.{
                        Text("Original Response")
                            .font(13, 400, .palette(.text_color)),
                        TextFmt("{d}", .{resp.status_code})
                            .font(13, 600, statusColor(resp.status_code)),
                    });
                    Box()
                        .layout(.left_center)
                        .spacing(8)
                        .children({
                        TextFmt("{d}ms", .{resp.elapsed_ms})
                            .font(13, 300, .palette(.text_color))
                            .end();
                    });
                });

                // Response body
                Box()
                    .background(.transparentize(.palette(.border_color_light), 0.5))
                    .padding(.all(8))
                    .radius(.all(4))
                    .children({
                    Text(truncateBody(resp.body, 500))
                        .font(12, 300, .palette(.text_color))
                        .fontFamily("IBM Plex Mono,monospace")
                        .end();
                });
            });
        }
    });
}

// ── Diff Tab ────────────────────────────────────────────────────────

fn renderDiffTab(_: *ErrorStore.ErrorEvent) void {
    if (ReplayStore.status == .replaying) {
        Box()
            .width(.percent(100))
            .height(.px(200))
            .layout(.center)
            .children({
            Stack()
                .layout(.center)
                .spacing(8)
                .children({
                // Vapor.Svg(.{ .svg = @embedFile("loader.svg"), .override = true })
                //     .size(.px(36))
                //     .end();
                Text("Replaying request...")
                    .font(14, 300, .palette(.text_color))
                    .end();
            });
        });
        return;
    }

    if (ReplayStore.error_message) |msg| {
        Box()
            .width(.percent(100))
            .padding(.all(12))
            .children({
            Stack()
                .width(.percent(100))
                .padding(.all(12))
                .children({
                TextFmt("Error ID: {s}", .{@tagName(msg.kind)})
                    .font(13, 300, .palette(.text_color))
                    .fontFamily("IBM Plex Mono,monospace")
                    .end();
                TextFmt("Status Code: {d}", .{msg.code})
                    .font(13, 300, .palette(.text_color))
                    .fontFamily("IBM Plex Mono,monospace")
                    .end();
                TextFmt("{s}: {s}", .{ Vapor.utils.toUpperCase(@tagName(msg.kind), .frame), msg.url })
                    .font(13, 300, .palette(.text_color))
                    .fontFamily("IBM Plex Mono,monospace")
                    .end();
                TextFmt("Elapsed Time: {d}ms", .{msg.elapsed_ms})
                    .font(13, 300, .palette(.text_color))
                    .fontFamily("IBM Plex Mono,monospace")
                    .end();
                TextFmt("Message: {s}", .{msg.message})
                    .font(13, 300, .palette(.text_color))
                    .fontFamily("IBM Plex Mono,monospace")
                    .end();
            });
        });
        return;
    }

    const diff = ReplayStore.diff_result orelse {
        Box()
            .width(.percent(100))
            .height(.px(200))
            .layout(.center)
            .children({
            Stack()
                .layout(.center)
                .spacing(8)
                .children({
                Icon(.arrow_repeat)
                    .font(24, 300, .palette(.text_color))
                    .end();
                Text("Click \"Replay Request\" to compare responses")
                    .font(14, 300, .palette(.text_color))
                    .end();
            });
        });
        return;
    };

    Stack()
        .width(.percent(100))
        .spacing(16)
        .padding(.all(12))
        .children({

        // Fixed/not fixed banner
        if (diff.is_fixed) {
            Box()
                .width(.percent(100))
                .background(.transparentize(.palette(.text_color), 0.9))
                .border(.thin(.palette(.text_color)))
                .padding(.all(12))
                .radius(.all(4))
                .layout(.left_center)
                .spacing(8)
                .children({
                Icon(.check_circle)
                    .font(18, 300, .palette(.text_color))
                    .end();
                Text("Issue appears to be FIXED — response is now successful")
                    .font(14, 400, .palette(.text_color))
                    .end();
            });
        } else if (diff.status_changed) {
            Box()
                .width(.percent(100))
                .background(.transparentize(.palette(.tint), 0.9))
                .border(.thin(.palette(.tint)))
                .padding(.all(12))
                .radius(.all(4))
                .layout(.left_center)
                .spacing(8)
                .children({
                Icon(.exclamation_triangle)
                    .font(18, 300, .palette(.tint))
                    .end();
                Text("Status code changed but error persists")
                    .font(14, 400, .palette(.tint))
                    .end();
            });
        } else {
            Box()
                .width(.percent(100))
                .background(.transparentize(.palette(.danger), 0.9))
                .border(.thin(.palette(.danger)))
                .padding(.all(12))
                .radius(.all(4))
                .layout(.left_center)
                .spacing(8)
                .children({
                Icon(.x_circle)
                    .font(18, 300, .palette(.danger))
                    .end();
                Text("Issue NOT fixed — same error response")
                    .font(14, 400, .palette(.danger))
                    .end();
            });
        }

        // Status comparison
        Box()
            .width(.percent(100))
            .spacing(16)
            .children({
            Box()
                .width(.percent(50))
                .border(.thin(.palette(.border_color_light)))
                .padding(.all(12))
                .children({
                Stack()
                    .spacing(4)
                    .children({
                    Text("Original")
                        .font(12, 300, .palette(.text_color))
                        .end();
                    TextFmt("{d}", .{diff.original_status})
                        .font(24, 600, statusColor(diff.original_status))
                        .fontFamily("IBM Plex Mono,monospace")
                        .end();
                    TextFmt("{d}ms", .{diff.original_elapsed})
                        .font(11, 300, .palette(.text_color))
                        .fontFamily("IBM Plex Mono,monospace")
                        .end();
                });
            });
            Box()
                .width(.percent(50))
                .border(.thin(.palette(.border_color_light)))
                .padding(.all(12))
                .children({
                Stack()
                    .spacing(4)
                    .children({
                    Text("Replayed")
                        .font(12, 300, .palette(.text_color))
                        .end();
                    TextFmt("{d}", .{diff.replayed_status})
                        .font(24, 600, statusColor(diff.replayed_status))
                        .fontFamily("IBM Plex Mono,monospace")
                        .end();
                    TextFmt("{d}ms", .{diff.replayed_elapsed})
                        .font(11, 300, .palette(.text_color))
                        .fontFamily("IBM Plex Mono,monospace")
                        .end();
                });
            });
        });

        // Body diff
        Text("Body Diff")
            .font(14, 400, .palette(.text_color))
            .end();

        Box()
            .width(.percent(100))
            .border(.thin(.palette(.border_color_light)))
            .radius(.all(4))
            .children({
            Stack()
                .width(.percent(100))
                .children({
                for (diff.body_diff) |line| {
                    const bg = switch (line.kind) {
                        .added => Vapor.Types.Color.transparentize(.palette(.text_color), 0.9),
                        .removed => Vapor.Types.Color.transparentize(.palette(.danger), 0.9),
                        .changed => Vapor.Types.Color.transparentize(.palette(.tint), 0.9),
                        .same => Vapor.Types.Color.transparent,
                    };
                    const prefix = switch (line.kind) {
                        .added => "+ ",
                        .removed => "- ",
                        .changed => "~ ",
                        .same => "  ",
                    };
                    const display = switch (line.kind) {
                        .added => line.replayed,
                        .removed => line.original,
                        .changed => Vapor.fmtArena("{s} → {s}", .{ line.original, line.replayed }, .frame),
                        .same => line.original,
                    };

                    Box()
                        .width(.percent(100))
                        .background(bg)
                        .padding(.xy(8, 4))
                        .children({
                        TextFmt("{s}{s}", .{ prefix, display })
                            .font(12, 300, .palette(.text_color))
                            .fontFamily("IBM Plex Mono,monospace")
                            .end();
                    });
                }
            });
        });
    });
}

// ── Metadata Tab ────────────────────────────────────────────────────

// ════════════════════════════════════════════════════════════════════
// Replace renderMetadataTab() in ErrorDetailPanel.zig with this version.
// Shows the new context fields: environment, release, user_agent, session, url.
// ════════════════════════════════════════════════════════════════════

fn renderMetadataTab(err: *ErrorStore.ErrorEvent) void {
    Stack()
        .width(.percent(100))
        .spacing(4)
        .padding(.all(12))
        .children({

        // Identity
        MetadataRow("Error ID: ", err.id);
        MetadataRow("Fingerprint: ", err.fingerprint);

        // Location
        MetadataRow("Route: ", err.route);
        MetadataRow("URL: ", err.url);

        // Deployment
        MetadataRow("Environment: ", err.environment);
        MetadataRow("Release: ", err.release);

        // User context
        MetadataRow("User ID: ", err.user_id);
        MetadataRow("Session: ", err.session_id);
        MetadataRow("User Agent: ", err.user_agent);

        // Timing
        MetadataRow("First Seen: ", formatTimestamp(err.first_seen));
        MetadataRow("Last Seen: ", formatTimestamp(err.last_seen));
        MetadataRow("Occurrences: ", Vapor.fmtArena("{d}", .{err.occurrence_count}, .frame));

        MetadataRow("Args", current_args);

        // Request context (the fetch call that triggered the error)
        if (err.request) |req| {
            Box()
                .width(.percent(100))
                .padding(.xy(0, 8))
                .spacing(4)
                .children({
                Text("Triggering Request")
                    .font(14, 400, .palette(.text_color))
                    .end();
                MetadataRow("Method: ", req.method.label());
                MetadataRow("URL: ", req.url);
                if (req.status_code) |code| {
                    MetadataRow("Status: ", Vapor.fmtArena("{d}", .{code}, .frame));
                }
                if (req.elapsed_ms) |ms| {
                    MetadataRow("Elapsed: ", Vapor.fmtArena("{d}ms", .{ms}, .frame));
                }
            });
        }

        // Legacy fields
        MetadataRow("Handler: ", err.handler);
        MetadataRow("Middleware: ", err.middleware);

        if (err.tags.len > 0) {
            Box()
                .width(.percent(100))
                .padding(.xy(0, 8))
                .spacing(4)
                .children({
                Text("Tags")
                    .fontSize(20)
                    .end();
                Box()
                    .wrap(.wrap)
                    .spacing(4)
                    .children({
                    for (err.tags) |tag| {
                        TagBadge(tag);
                    }
                });
            });
        }
    });
}
pub fn BracketComponent(_: *Tabs, name: []const u8, is_active: bool) void {
    Vapor.TextFmt("{{{s}}}", .{Vapor.utils.toLowerCase(name, .frame)})
        .pointer()
        .fontFamily("IBM Plex Sans,monospace")
        .font(16, 300, if (is_active) Theme.text else Theme.text_secondary)
        .whiteSpace(.nowrap)
        .end();
}

// ════════════════════════════════════════════════════════════════════
// Add these to ErrorDetailPanel.zig
// ════════════════════════════════════════════════════════════════════

// ── Event type helpers ──────────────────────────────────────────────

fn eventTypeIcon(event_type: []const u8) Vapor.IconTokens {
    if (std.mem.eql(u8, event_type, "click")) return .cursor;
    if (std.mem.eql(u8, event_type, "dblclick")) return .cursor_fill;
    if (std.mem.eql(u8, event_type, "input")) return .input_cursor_text;
    if (std.mem.eql(u8, event_type, "scroll")) return .arrows_expand;
    if (std.mem.eql(u8, event_type, "hover")) return .hand_index;
    if (std.mem.eql(u8, event_type, "mousemove")) return .arrows_move;
    if (std.mem.eql(u8, event_type, "state_change")) return .gear;
    return .record_circle;
}

/// Each kind has its icon; a change of state stands out in the accent.
fn eventTypeColor(event_type: []const u8) Vapor.Types.Color {
    if (std.mem.eql(u8, event_type, "state_change")) return .palette(.tint);
    return .palette(.text_color);
}

// ── Events (Breadcrumbs) Tab ────────────────────────────────────────

fn renderEventsTab(err: *ErrorStore.ErrorEvent) void {
    Stack()
        .width(.percent(100))
        .spacing(4)
        .padding(.all(12))
        .children({

        // Header
        Box()
            .width(.percent(100))
            .layout(.x_between_center)
            .padding(.xy(0, 8))
            .children({
            Text("User Actions (Breadcrumbs)")
                .font(14, 400, .palette(.text_color))
                .end();
            if (err.events_loaded) {
                TextFmt("{d} event{s}", .{ err.trace_events.len, if (err.trace_events.len == 1) "" else "s" })
                    .font(12, 300, .palette(.text_color))
                    .end();
            }
        });

        if (!err.events_loaded) {
            Box()
                .width(.expand)
                .height(.px(120))
                .layout(.center)
                .children({
                Text("Loading events...")
                    .font(14, 300, .palette(.text_color))
                    .end();
            });
        } else if (err.trace_events.len == 0) {
            Box()
                .width(.expand)
                .height(.px(120))
                .layout(.center)
                .children({
                Stack()
                    .layout(.center)
                    .spacing(8)
                    .children({
                    Icon(.clock_history)
                        .font(32, 300, .palette(.border_color_light))
                        .end();
                    Text("No trace events recorded for this error")
                        .font(14, 300, .palette(.text_color))
                        .end();
                });
            });
        } else {
            // Timeline: each event is a dot + line + content
            Stack()
                .width(.percent(100))
                .spacing(0)
                .children({
                for (err.trace_events, 0..) |event, i| {
                    const is_last = (i == err.trace_events.len - 1);
                    const color = eventTypeColor(event.event_type);

                    Box()
                        .width(.percent(100))
                        .layout(.top_left)
                        .spacing(12)
                        .padding(.xy(4, 0))
                        .children({

                        // Timeline dot + connector
                        Stack()
                            .width(.px(24))
                            .layout(.center)
                            .children({
                            Box()
                                .size(.squarePx(10))
                                .background(color)
                                .radius(.all(5))
                                .children({});
                            if (!is_last) {
                                Box()
                                    .width(.px(2))
                                    .height(.px(32))
                                    .background(.palette(.border_color_light))
                                    .children({});
                            }
                        });

                        // Event content
                        Stack()
                            .width(.expand)
                            .spacing(2)
                            .children({
                            // Type + element
                            Box()
                                .layout(.left_center)
                                .spacing(8)
                                .children({
                                Icon(eventTypeIcon(event.event_type))
                                    .font(12, 300, color)
                                    .end();
                                Text(event.event_type)
                                    .font(13, 400, .palette(.text_color))
                                    .fontFamily("IBM Plex Mono,monospace")
                                    .end();
                                if (event.element_id.len > 0) {
                                    Text(event.element_id)
                                        .font(11, 300, .palette(.tint))
                                        .fontFamily("IBM Plex Mono,monospace")
                                        .end();
                                }
                            });

                            // Delta time (negative = before crash)
                            TextFmt("{d}ms before crash", .{@as(i64, @intCast(-event.delta_ms))})
                                .font(11, 300, .palette(.text_color))
                                .end();

                            // Args preview
                            // if (event.serialized_args.len > 2) {
                            for (event.serialized_args) |arg| {
                                Text(truncateBody(arg, 80))
                                    .font(11, 300, .palette(.text_color))
                                    .fontFamily("IBM Plex Mono,monospace")
                                    .end();
                            }
                            // }

                            Box().height(.px(8)).children({});
                        });
                    });
                }

                // Crash marker
                Box()
                    .width(.percent(100))
                    .layout(.left_center)
                    .spacing(12)
                    .padding(.xy(4, 4))
                    .children({
                    Box()
                        .size(.squarePx(10))
                        .background(.palette(.danger))
                        .radius(.all(5))
                        .children({});
                    Box()
                        .layout(.left_center)
                        .spacing(6)
                        .children({
                        Icon(.exclamation_triangle)
                            .font(12, 300, .palette(.danger))
                            .end();
                        Text("CRASH")
                            .font(13, 600, .palette(.danger))
                            .fontFamily("IBM Plex Mono,monospace")
                            .end();
                    });
                });
            });
        }
    });
}

pub var current_args: []const u8 = "";

// ── Main Render ─────────────────────────────────────────────────────

fn backToList() void {
    ErrorStore.phone_detail = false;
}

pub fn render() void {
    const err = ErrorStore.selected_error orelse {
        // Empty state
        Box()
            .width(.expand)
            .responsive(.mobile, .{ .flex_type = if (ErrorStore.phone_detail) null else .hidden })
            .height(.percent(100))
            .layout(.center)
            .children({
            Stack()
                .layout(.center)
                .spacing(12)
                .children({
                Icon(.bug)
                    .font(48, 100, .palette(.border_color_light))
                    .end();
                Text("Select an error to view details")
                    .font(16, 300, .palette(.text_color))
                    .end();
                Text("Stack traces, request snapshots, and replay tools will appear here")
                    .font(13, 300, .palette(.text_color))
                    .end();
            });
        });
        return;
    };

    Stack()
        .width(.expand)
        // On a phone, only once an error is tapped (see ErrorListPanel).
        .responsive(.mobile, .{ .flex_type = if (ErrorStore.phone_detail) null else .hidden })
        .height(.percent(100))
        .scroll(.none())
        .children({

        // Back to the list, on a phone.
        Vapor.Button(backToList, .{})
            .showOn(.mobile)
            .ariaLabel("Back to the errors")
            .width(.percent(100))
            .layout(.left_center)
            .spacing(8)
            .padding(.xy(16, 10))
            .border(.bottom(1, .palette(.border_color_light)))
            .background(.transparent)
            .pointer()
            .children({
            Icon(.arrow_left).font(16, 300, .palette(.text_color)).end();
            Text("Errors").font(14, 300, .palette(.text_color)).end();
        });

        // Error header
        Box()
            .width(.percent(100))
            .padding(.all(16))
            .border(.bottom(1, .palette(.border_color_light)))
            .spacing(12)
            .wrap(.wrap)
            .height(.px(114))
            .responsive(.mobile, .{ .size = .h(.auto) })
            .children({

            // Title row: on a phone the actions go under the title.
            Box()
                .width(.percent(100))
                .layout(.x_between_center)
                .responsive(.mobile, .{ .flex_wrap = .wrap, .spacing = 8 })
                .children({
                Box()
                    .layout(.left_center)
                    .spacing(8)
                    .children({
                    SeverityBadge(err.severity).fontSize(18).end();
                    Text(err.title)
                        .font(16, 400, .palette(.text_color))
                        .end();
                });

                // Action buttons
                Box()
                    .spacing(4)
                    .children({
                    if (!err.resolved) {
                        Vapor.Button(onResolve, .{err})
                            .padding(.xy(8, 4))
                            .height(.px(36))
                            .pointer()
                            // The page's main action, in the theme's accent.
                            .background(.palette(.tint))
                            .border(.thin(.palette(.tint)))
                            .textColor(.palette(.background))
                            .hover(.{ .background = .palette(.background), .text_color = .palette(.tint) })
                            .children({
                            Text("Resolve")
                                .font(12, 300, null)
                                .end();
                        });
                    } else {
                        Vapor.Button(onUnresolve, .{err})
                            .padding(.xy(8, 4))
                            .height(.px(36))
                            .pointer()
                            .border(.thin(.palette(.border_color_light)))
                            .textColor(.palette(.text_color))
                            .hover(.{ .background = .palette(.text_color), .text_color = .palette(.background) })
                            .children({
                            Text("Unresolve")
                                .font(12, 300, null)
                                .end();
                        });
                    }
                    Vapor.Button(onIgnore, .{err})
                        .padding(.xy(8, 4))
                        .height(.px(36))
                        .pointer()
                        .border(.thin(.palette(.border_color_light)))
                        .textColor(.palette(.text_color))
                        .hover(.{ .background = .palette(.text_color), .text_color = .palette(.background) })
                        .children({
                        Text(if (err.ignored) "Unignore" else "Ignore")
                            .font(12, 300, null)
                            .end();
                    });
                    Vapor.Button(onDelete, .{err})
                        .ariaLabel(if (isConfirming(err)) "Delete? Press again" else "Delete this error")
                        .height(.px(36))
                        .width(if (isConfirming(err)) .auto else .px(36))
                        .padding(if (isConfirming(err)) .xy(8, 4) else .all(0))
                        .layout(.center)
                        .spacing(6)
                        .pointer()
                        .border(.thin(.palette(.danger)))
                        .textColor(.palette(.danger))
                        .hover(.{ .background = .palette(.danger), .text_color = .white })
                        .children({
                        Icon(.trash)
                            .fontSize(14)
                            .end();
                        if (isConfirming(err)) {
                            Text("Delete? Press again")
                                .font(12, 300, null)
                                .whiteSpace(.nowrap)
                                .end();
                        }
                    });
                });
            });

            // Error message
            Text(err.message)
                .font(13, 300, .palette(.text_color))
                .fontFamily("IBM Plex Mono,monospace")
                .end();
        });

        // Tab bar, which scrolls sideways on a phone.
        Box()
            .width(.percent(100))
            .padding(.xy(16, 8))
            .responsive(.mobile, .{ .scroll = .scrollX() })
            .border(.bottom(1, .palette(.border_color_light)))
            .children({
            detail_tab = Tabs.create("error-detail-tabs", &.{
                "Stack Trace",
                "Request",
                "Diff",
                "Metadata",
                "Events",
            })
                .Trigger(BracketComponent);
        });

        // Tab content
        Box()
            .width(.percent(100))
            .height(.expand)
            .scroll(.scrollY())
            .children({
            switch (detail_tab) {
                0 => renderStackTrace(err),
                1 => renderRequestTab(err),
                2 => renderDiffTab(err),
                3 => renderMetadataTab(err),
                4 => renderEventsTab(err),
                else => {},
            }
        });
    });
}
