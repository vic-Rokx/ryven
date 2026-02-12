const std = @import("std");
const Vapor = @import("vapor");

const Opaque = @import("../../components/Opaque.zig");
const Icon = Vapor.Icon;
const Box = Vapor.Box;
const Stack = Vapor.Stack;
const Text = Vapor.Text;
const TextFmt = Vapor.TextFmt;
const Tabs = Opaque.Tabs;
const Button = Opaque.Button;

const ErrorStore = @import("ErrorStore.zig");
const ReplayStore = @import("ReplayStore.zig");
const Theme = @import("../acorn/Overview.zig").Theme;

// ── State ────────────────────────────────────────────────────────────

var detail_tab: usize = 0;
var stack_show_all: bool = false;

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

fn onDelete(err: *ErrorStore.ErrorEvent) void {
    ErrorStore.deleteError(err);
}

fn toggleStackAll() void {
    stack_show_all = !stack_show_all;
}

// ── Helpers ─────────────────────────────────────────────────────────

fn formatTimestamp(ts: i64) []const u8 {
    const dt = Vapor.DateTime.fromTimestamp(ts) catch return "unknown";
    return Vapor.fmtArena("{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}:{d:0>2}", .{
        dt.year, dt.month, dt.day, dt.hour, dt.minute, dt.second,
    }, .frame);
}

fn statusColor(code: u32) Vapor.Types.Color {
    if (code >= 200 and code < 300) return .hex("#10b981");
    if (code >= 300 and code < 400) return .hex("#f59e0b");
    if (code >= 400) return .hex("#ef4444");
    return .palette(.text_color);
}

fn truncateBody(body: []const u8, max: usize) []const u8 {
    if (body.len <= max) return body;
    return body[0..max];
}

// ── Sub-components ──────────────────────────────────────────────────

fn SeverityBadge(severity: ErrorStore.Severity) void {
    Box()
        .padding(.xy(8, 4))
        .background(.{ .color = severity.color() })
        .radius(.all(3))
        .children({
        Text(severity.label())
            .font(12, 600, .hex("#ffffff"))
            .fontFamily("IBM Plex Mono,monospace")
            .end();
    });
}

fn MethodBadge(method: ErrorStore.Method) void {
    Box()
        .padding(.xy(6, 2))
        .background(.{ .color = method.color() })
        .radius(.all(2))
        .children({
        Text(method.label())
            .font(11, 600, .hex("#ffffff"))
            .fontFamily("IBM Plex Mono,monospace")
            .end();
    });
}

fn MetadataRow(comptime label_text: []const u8, value: []const u8) void {
    if (value.len == 0) return;
    Box()
        .width(.percent(100))
        .layout(.left_center)
        .spacing(8)
        .padding(.xy(0, 4))
        .children({
        Text(label_text)
            .font(12, 500, .palette(.tint))
            .fontFamily("IBM Plex Mono,monospace")
            .end();
        Text(value)
            .font(12, 300, .palette(.text_color))
            .fontFamily("IBM Plex Mono,monospace")
            .end();
    });
}

fn TagBadge(tag: []const u8) void {
    Box()
        .padding(.xy(6, 2))
        .background(.transparentize(.palette(.tint), 0.85))
        .border(.simple(.palette(.tint)))
        .radius(.all(3))
        .children({
        Text(tag)
            .font(11, 300, .palette(.tint))
            .fontFamily("IBM Plex Mono,monospace")
            .end();
    });
}

// ── Stack Trace Tab ─────────────────────────────────────────────────

fn renderStackTrace(err: *ErrorStore.ErrorEvent) void {
    Stack()
        .width(.percent(100))
        .spacing(2)
        .padding(.all(12))
        .children({

        // Toggle app-only vs all
        Box()
            .width(.percent(100))
            .layout(.x_between_center)
            .padding(.xy(0, 8))
            .children({
            Text("Stack Trace")
                .font(14, 400, .palette(.text_color))
                .end();
            Vapor.ButtonCtx(toggleStackAll, .{})
                .padding(.xy(8, 4))
                .pointer()
                .border(.simple(.palette(.border_color_light)))
                .textColor(.palette(.text_color))
                .hover(.{ .background = .palette(.tint), .text_color = .palette(.background) })
                .children({
                Text(if (stack_show_all) "App Only" else "Show All")
                    .font(11, 300, null)
                    .fontFamily("IBM Plex Mono,monospace")
                    .end();
            });
        });

        // Frames
        for (err.stack_frames, 0..) |frame, i| {
            if (!stack_show_all and !frame.is_app_code) continue;

            const is_top = (i == 0);
            Box()
                .width(.percent(100))
                .border(.sharp(
                    .all(1),
                    if (is_top) .hex("#ef4444") else .palette(.border_color_light),
                ))
                .background(if (is_top) .transparentize(.hex("#ef4444"), 0.95) else .transparent)
                .padding(.all(10))
                .spacing(4)
                .children({

                // Function name
                Box()
                    .width(.percent(100))
                    .layout(.left_center)
                    .spacing(6)
                    .children({
                    if (!frame.is_app_code) {
                        Box()
                            .padding(.xy(4, 1))
                            .background(.palette(.border_color_light))
                            .radius(.all(2))
                            .children({
                            Text("lib")
                                .font(9, 300, .palette(.text_color))
                                .end();
                        });
                    }
                    Text(frame.function)
                        .font(13, 400, if (is_top) .hex("#ef4444") else .palette(.text_color))
                        .fontFamily("IBM Plex Mono,monospace")
                        .end();
                });

                // File + line
                TextFmt("{s}:{d}:{d}", .{ frame.file, frame.line, frame.column })
                    .font(11, 300, .palette(.text_color))
                    .fontFamily("IBM Plex Mono,monospace")
                    .end();
            });
        }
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
            Vapor.ButtonCtx(onReplay, .{err})
                .padding(.xy(12, 6))
                .pointer()
                .background(.hex("#8b5cf6"))
                .radius(.all(4))
                .hover(.{ .background = .hex("#7c3aed") })
                .children({
                Box()
                    .layout(.left_center)
                    .spacing(6)
                    .children({
                    Icon(.arrow_repeat)
                        .font(14, 300, .hex("#ffffff"))
                        .end();
                    Text("Replay Request")
                        .font(13, 400, .hex("#ffffff"))
                        .fontFamily("IBM Plex Mono,monospace")
                        .end();
                });
            });

            // Open in Router
            Vapor.ButtonCtx(onOpenInRouter, .{err})
                .padding(.xy(12, 6))
                .pointer()
                .background(.palette(.tint))
                .radius(.all(4))
                .hover(.{ .background = .hex("#222160") })
                .children({
                Box()
                    .layout(.left_center)
                    .spacing(6)
                    .children({
                    Icon(.send)
                        .font(14, 300, .palette(.background))
                        .end();
                    Text("Open in API Tester")
                        .font(13, 400, .palette(.background))
                        .fontFamily("IBM Plex Mono,monospace")
                        .end();
                });
            });
        });

        // Request details
        Box()
            .width(.percent(100))
            .border(.simple(.palette(.border_color_light)))
            .padding(.all(12))
            .spacing(8)
            .children({

            // Method + URL
            Box()
                .width(.percent(100))
                .layout(.left_center)
                .spacing(8)
                .children({
                MethodBadge(req.method);
                Text(req.url)
                    .font(13, 300, .palette(.text_color))
                    .fontFamily("IBM Plex Mono,monospace")
                    .end();
            });

            // Headers
            if (req.headers.len > 0) {
                Stack()
                    .width(.percent(100))
                    .spacing(2)
                    .padding(.xy(0, 8))
                    .children({
                    Text("Headers")
                        .font(12, 500, .palette(.tint))
                        .fontFamily("IBM Plex Mono,monospace")
                        .end();
                    for (req.headers) |header| {
                        Box()
                            .width(.percent(100))
                            .layout(.left_center)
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
                    .width(.percent(100))
                    .spacing(4)
                    .padding(.xy(0, 8))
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
                .width(.percent(100))
                .border(.simple(.palette(.border_color_light)))
                .padding(.all(12))
                .spacing(8)
                .children({

                Box()
                    .width(.percent(100))
                    .layout(.x_between_center)
                    .children({
                    Text("Original Response")
                        .font(13, 400, .palette(.text_color))
                        .end();
                    Box()
                        .layout(.left_center)
                        .spacing(8)
                        .children({
                        TextFmt("{d}", .{resp.status_code})
                            .font(13, 600, statusColor(resp.status_code))
                            .fontFamily("IBM Plex Mono,monospace")
                            .end();
                        TextFmt("{d}ms", .{resp.elapsed_ms})
                            .font(11, 300, .palette(.text_color))
                            .fontFamily("IBM Plex Mono,monospace")
                            .end();
                    });
                });

                // Response body
                Box()
                    .width(.percent(100))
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
            Box()
                .width(.percent(100))
                .border(.simple(.hex("#ef4444")))
                .padding(.all(12))
                .children({
                Text(msg)
                    .font(13, 300, .hex("#ef4444"))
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
                .background(.transparentize(.hex("#10b981"), 0.9))
                .border(.simple(.hex("#10b981")))
                .padding(.all(12))
                .radius(.all(4))
                .layout(.left_center)
                .spacing(8)
                .children({
                Icon(.check_circle)
                    .font(18, 300, .hex("#10b981"))
                    .end();
                Text("Issue appears to be FIXED — response is now successful")
                    .font(14, 400, .hex("#10b981"))
                    .end();
            });
        } else if (diff.status_changed) {
            Box()
                .width(.percent(100))
                .background(.transparentize(.hex("#f59e0b"), 0.9))
                .border(.simple(.hex("#f59e0b")))
                .padding(.all(12))
                .radius(.all(4))
                .layout(.left_center)
                .spacing(8)
                .children({
                Icon(.exclamation_triangle)
                    .font(18, 300, .hex("#f59e0b"))
                    .end();
                Text("Status code changed but error persists")
                    .font(14, 400, .hex("#f59e0b"))
                    .end();
            });
        } else {
            Box()
                .width(.percent(100))
                .background(.transparentize(.hex("#ef4444"), 0.9))
                .border(.simple(.hex("#ef4444")))
                .padding(.all(12))
                .radius(.all(4))
                .layout(.left_center)
                .spacing(8)
                .children({
                Icon(.x_circle)
                    .font(18, 300, .hex("#ef4444"))
                    .end();
                Text("Issue NOT fixed — same error response")
                    .font(14, 400, .hex("#ef4444"))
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
                .border(.simple(.palette(.border_color_light)))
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
                .border(.simple(.palette(.border_color_light)))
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
            .border(.simple(.palette(.border_color_light)))
            .radius(.all(4))
            .children({
            Stack()
                .width(.percent(100))
                .children({
                for (diff.body_diff) |line| {
                    const bg = switch (line.kind) {
                        .added => Vapor.Types.Color.transparentize(.hex("#10b981"), 0.9),
                        .removed => Vapor.Types.Color.transparentize(.hex("#ef4444"), 0.9),
                        .changed => Vapor.Types.Color.transparentize(.hex("#f59e0b"), 0.9),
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
                        .background(.{ .color = bg })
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

fn renderMetadataTab(err: *ErrorStore.ErrorEvent) void {
    Stack()
        .width(.percent(100))
        .spacing(4)
        .padding(.all(12))
        .children({

        MetadataRow("Error ID", err.id);
        MetadataRow("Route", err.route);
        MetadataRow("Handler", err.handler);
        MetadataRow("Middleware", err.middleware);
        MetadataRow("Environment", err.environment);
        MetadataRow("Release", err.release);
        MetadataRow("User ID", err.user_id);
        MetadataRow("First Seen", formatTimestamp(err.first_seen));
        MetadataRow("Last Seen", formatTimestamp(err.last_seen));
        MetadataRow("Occurrences", Vapor.fmtArena("{d}", .{err.occurrence_count}, .frame));

        // Tags
        if (err.tags.len > 0) {
            Box()
                .width(.percent(100))
                .padding(.xy(0, 8))
                .spacing(4)
                .children({
                Text("Tags")
                    .font(12, 500, .palette(.tint))
                    .fontFamily("IBM Plex Mono,monospace")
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

// ── Main Render ─────────────────────────────────────────────────────

pub fn render() void {
    const err = ErrorStore.selected_error orelse {
        // Empty state
        Box()
            .width(.expand)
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
        .height(.percent(100))
        .scroll(.none())
        .children({

        // Error header
        Box()
            .width(.percent(100))
            .padding(.all(16))
            .border(.bottom(1, .palette(.border_color_light)))
            .spacing(12)
            .wrap(.wrap)
            .children({

            // Title row
            Box()
                .width(.percent(100))
                .layout(.x_between_center)
                .children({
                Box()
                    .layout(.left_center)
                    .spacing(8)
                    .children({
                    SeverityBadge(err.severity);
                    Text(err.title)
                        .font(16, 400, .palette(.text_color))
                        .end();
                });

                // Action buttons
                Box()
                    .spacing(4)
                    .children({
                    if (!err.resolved) {
                        Vapor.ButtonCtx(onResolve, .{err})
                            .padding(.xy(8, 4))
                            .pointer()
                            .border(.simple(.hex("#10b981")))
                            .textColor(.hex("#10b981"))
                            .hover(.{ .background = .hex("#10b981"), .text_color = .hex("#ffffff") })
                            .children({
                            Text("Resolve")
                                .font(12, 300, null)
                                .fontFamily("IBM Plex Mono,monospace")
                                .end();
                        });
                    } else {
                        Vapor.ButtonCtx(onUnresolve, .{err})
                            .padding(.xy(8, 4))
                            .pointer()
                            .border(.simple(.hex("#f59e0b")))
                            .textColor(.hex("#f59e0b"))
                            .hover(.{ .background = .hex("#f59e0b"), .text_color = .hex("#ffffff") })
                            .children({
                            Text("Unresolve")
                                .font(12, 300, null)
                                .fontFamily("IBM Plex Mono,monospace")
                                .end();
                        });
                    }
                    Vapor.ButtonCtx(onIgnore, .{err})
                        .padding(.xy(8, 4))
                        .pointer()
                        .border(.simple(.palette(.border_color_light)))
                        .textColor(.palette(.text_color))
                        .hover(.{ .background = .palette(.text_color), .text_color = .palette(.background) })
                        .children({
                        Text(if (err.ignored) "Unignore" else "Ignore")
                            .font(12, 300, null)
                            .fontFamily("IBM Plex Mono,monospace")
                            .end();
                    });
                    Vapor.ButtonCtx(onDelete, .{err})
                        .padding(.xy(8, 4))
                        .pointer()
                        .border(.simple(.hex("#ef4444")))
                        .textColor(.hex("#ef4444"))
                        .hover(.{ .background = .hex("#ef4444"), .text_color = .hex("#ffffff") })
                        .children({
                        Icon(.trash)
                            .fontSize(12)
                            .end();
                    });
                });
            });

            // Error message
            Text(err.message)
                .font(13, 300, .palette(.text_color))
                .fontFamily("IBM Plex Mono,monospace")
                .end();
        });

        // Tab bar
        Box()
            .width(.percent(100))
            .padding(.xy(16, 8))
            .border(.bottom(1, .palette(.border_color_light)))
            .children({
            detail_tab = Tabs.NavBar("error-detail-tabs", &.{
                "Stack Trace",
                "Request",
                "Diff",
                "Metadata",
            });
        });

        // Tab content
        Box()
            .width(.percent(100))
            .height(.expand)
            .scroll(.scroll_y())
            .children({
            switch (detail_tab) {
                0 => renderStackTrace(err),
                1 => renderRequestTab(err),
                2 => renderDiffTab(err),
                3 => renderMetadataTab(err),
                else => {},
            }
        });
    });
}
