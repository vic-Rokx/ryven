const std = @import("std");
const Vapor = @import("vapor");
const RequestStore = @import("RequestStore.zig");

const Opaque = @import("../../components/Opaque.zig");
const Field = Opaque.Field;
const Icon = Vapor.Icon;
const Box = Vapor.Box;
const Stack = Vapor.Stack;
const Text = Vapor.Text;

// ── State ────────────────────────────────────────────────────────────

// We use stable string pointers for the Field component bindings.
// These are rebuilt each frame from the current request's headers.

var key_ptrs: Vapor.Array(*[]const u8) = undefined;
var value_ptrs: Vapor.Array(*[]const u8) = undefined;
var allocator: std.mem.Allocator = undefined;

// ── Lifecycle ────────────────────────────────────────────────────────

pub fn init(alloc: std.mem.Allocator) void {
    allocator = alloc;
    key_ptrs = Vapor.Array(*[]const u8).init(alloc);
    value_ptrs = Vapor.Array(*[]const u8).init(alloc);
}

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

// ── Actions ──────────────────────────────────────────────────────────

fn addHeader() void {
    RequestStore.addHeader(RequestStore.currentIndex());
}

const RemoveCtx = struct {
    header_idx: usize,
};

fn removeHeader(ctx: RemoveCtx) void {
    RequestStore.removeHeader(RequestStore.currentIndex(), ctx.header_idx);
}

const ToggleCtx = struct {
    header_idx: usize,
};

fn toggleHeader(ctx: ToggleCtx) void {
    RequestStore.toggleHeader(RequestStore.currentIndex(), ctx.header_idx);
}

// ── Render ───────────────────────────────────────────────────────────

pub fn render() void {
    const req = RequestStore.currentRequestPtr();
    const headers = req.headers;

    Stack()
        .width(.percent(100))
        .height(.expand)
        .padding(.all(12))
        .spacing(8)
        .scroll(.scroll_y())
        .children({

        // Header row labels
        if (headers.len > 0) {
            Box()
                .width(.percent(100))
                .spacing(8)
                .children({
                Box()
                    .width(.percent(35))
                    .children({
                    Text("Key")
                        .font(12, 300, .palette(.text_color))
                        .end();
                });
                Box()
                    .width(.percent(35))
                    .children({
                    Text("Value")
                        .font(12, 300, .palette(.text_color))
                        .end();
                });
            });
        }

        // Header rows
        for (headers, 0..) |*header, hi| {
            Box()
                .width(.percent(100))
                .spacing(8)
                .layout(.left_center)
                .children({

                // Key field
                Box()
                    .width(.percent(35))
                    .children({
                    Field.create(.{
                        .label = "Key",
                        .value = .{ .string = &header.key },
                    }).Component(FieldComp);
                });

                // Value field
                Box()
                    .width(.percent(35))
                    .children({
                    Field.create(.{
                        .label = "Value",
                        .value = .{ .string = &header.value },
                    }).Component(FieldComp);
                });

                // Toggle enabled
                Vapor.ButtonCtx(toggleHeader, .{ToggleCtx{ .header_idx = hi }})
                    .size(.square_px(28))
                    .pointer()
                    .layout(.center)
                    .textColor(if (header.enabled) .hex("#10b981") else .palette(.border_color_light))
                    .hover(.{ .text_color = .palette(.tint) })
                    .children({
                    Icon(if (header.enabled) .check_circle else .circle)
                        .fontSize(14)
                        .end();
                });

                // Remove button
                Vapor.ButtonCtx(removeHeader, .{RemoveCtx{ .header_idx = hi }})
                    .size(.square_px(28))
                    .pointer()
                    .layout(.center)
                    .textColor(.palette(.text_color))
                    .hover(.{ .text_color = .hex("#ef4444") })
                    .children({
                    Icon(.x_lg)
                        .fontSize(12)
                        .end();
                });
            });
        }

        // Add header button
        Vapor.ButtonCtx(addHeader, .{})
            .padding(.xy(8, 4))
            .border(.simple(.palette(.border_color_light)))
            .pointer()
            .textColor(.palette(.text_color))
            .hover(.{ .background = .palette(.tint), .text_color = .palette(.background) })
            .children({
            Box()
                .layout(.left_center)
                .spacing(4)
                .children({
                Icon(.plus)
                    .fontSize(12)
                    .end();
                Text("Add Header")
                    .fontSize(12)
                    .fontFamily("IBM Plex Mono,monospace")
                    .end();
            });
        });
    });
}
