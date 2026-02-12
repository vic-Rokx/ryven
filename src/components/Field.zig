// ============================================================================
// Field.zig — Opaque input field component
// ============================================================================
//
// IMPORTANT: STABLE POINTER REQUIREMENT
// ──────────────────────────────────────
// When passing a `.value` to a Field, the pointer MUST be stable across
// render cycles. This means:
//
//   ✅ SAFE — Module-level `var`:
//       var my_url: []const u8 = "";
//       Field.create(.{ .value = .{ .string = &my_url } })
//
//   ✅ SAFE — Pointer to a field on a persist-allocated struct:
//       const state = Vapor.arena(.persist).create(MyState);
//       Field.create(.{ .value = .{ .string = &state.url } })
//
//   ❌ UNSAFE — Pointer into a growable array's items (may reallocate):
//       Field.create(.{ .value = .{ .string = &array.items[i].url } })
//
//   ❌ UNSAFE — Pointer to a temporary/return value:
//       Field.create(.{ .value = .{ .string = &getPtr().url } })
//
// The Field component stores the FieldValue (which contains the pointer)
// in a persistent hashmap keyed by stable_id. On subsequent renders it
// reuses the FIRST pointer it saw for that stable_id. If the original
// pointer becomes invalid (e.g. the backing array reallocated), the
// Field will read/write through a dangling pointer → crash or corruption.
//
// The fix is always: use a dedicated module-level `var` as the binding
// target, and sync it manually when switching contexts (tabs, etc.).
// See QueryStore.zig / RequestStore.zig for examples of this pattern.
//
// ============================================================================

const Vapor = @import("vapor");
const std = @import("std");
const Box = Vapor.Box;
const Text = Vapor.Text;
const TextField = Vapor.TextField;
const Stack = Vapor.Stack;
const Center = Vapor.Center;
const Icon = Vapor.Icon;
const Label = Vapor.Label;
const utils = Vapor.utils;

const default_font_family = "Barlow";

// ============================================================================
// Types
// ============================================================================

pub const FieldType = enum {
    string,
    number,
    password,
    email,
    credit_card,
    telephone,
    cvv,
    expiry,
    float,
};

/// The value binding for a Field.
///
/// Each variant holds a *stable* pointer to the backing data.
/// See the module-level doc comment for what "stable" means.
const FieldValue = union(enum) {
    string: *[]const u8,
    password: *[]const u8,
    number: *i32,
    bool: *bool,
    email: *[]const u8,
    credit_card: *[]const u8,
    telephone: *[]const u8,
    float: *f32,
};

pub const DefaultValue = union(enum) {
    string: []const u8,
    number: i32,
    bool: bool,
    float: f32,
};

const Callback = struct {
    value: FieldValue,
    on_change: ?*const fn (evt: *Vapor.Event) void = null,
    on_enter: ?*const fn (evt: *Vapor.Event) void = null,
};

// ============================================================================
// Field struct
// ============================================================================

const Field = @This();

label: ?[]const u8 = null,
field_name: []const u8 = "",
type: FieldType = .string,
trans_label: bool = false,

/// The value binding. MUST point to a stable address — see module doc.
/// Do not use a pointer derived from a render function local or a
/// growable array element; those can move on reallocation.
value: ?FieldValue = null,

config: Vapor.Types.TextFieldConfig = .{},
default_value: ?DefaultValue = null,
on_change: ?*const fn (evt: *Vapor.Event) void = null,
on_enter: ?*const fn (evt: *Vapor.Event) void = null,
id: ?[]const u8 = null,
placeholder: ?DefaultValue = null,
background: Vapor.Types.Background = .palette(.background),
_container: ?Vapor.Builder(.pure) = null,
is_focused: bool = false,

// ============================================================================
// Global State
// ============================================================================
//
// These maps are keyed by the component's stable UUID (from the Vapor
// virtual DOM). They persist across render cycles so that focus state
// and value bindings survive re-renders.

/// Tracks which field is currently focused, keyed by stable_id.
var focus_states: ?std.StringHashMap(bool) = null;

/// Stores the FieldValue (pointer) for each field instance.
/// Once a value is inserted for a given stable_id, it is NEVER updated —
/// the original pointer is reused on every subsequent render.
/// This is why the pointer must be stable.
var field_values: std.StringHashMap(FieldValue) = undefined;

/// Stores allocated Field structs created via `Field.create()`.
var fields: std.StringHashMap(*Field) = undefined;

// ============================================================================
// Lifecycle
// ============================================================================

pub fn new() void {
    focus_states = std.StringHashMap(bool).init(Vapor.arena(.persist));
    field_values = std.StringHashMap(FieldValue).init(Vapor.arena(.persist));
    fields = std.StringHashMap(*Field).init(Vapor.arena(.persist));
}

// ============================================================================
// Focus Handling
// ============================================================================

fn handleFocus(id: []const u8, _: *Vapor.Event) void {
    Vapor.print("Focus: {s}\n", .{id});
    if (focus_states != null) {
        focus_states.?.put(id, true) catch unreachable;
    }
}

fn handleBlur(id: []const u8, _: *Vapor.Event) void {
    Vapor.print("Blur: {s}\n", .{id});
    if (focus_states != null) {
        focus_states.?.put(id, false) catch unreachable;
    }
}

fn toggleFocus(id: []const u8, _: *Vapor.Event) void {
    if (focus_states == null) return;
    focus_states.?.put(id, true) catch unreachable;
}

// ============================================================================
// Value Management
// ============================================================================

/// Helper to extract a unique ID from the pointer address inside a FieldValue.
fn getPtrId(val: FieldValue) usize {
    return switch (val) {
        .string => |ptr| @intFromPtr(ptr),
        .number => |ptr| @intFromPtr(ptr),
        .bool => |ptr| @intFromPtr(ptr),
        .password => |ptr| @intFromPtr(ptr),
        .email => |ptr| @intFromPtr(ptr),
        .credit_card => |ptr| @intFromPtr(ptr),
        .telephone => |ptr| @intFromPtr(ptr),
        .float => |ptr| @intFromPtr(ptr),
    };
}

/// Inserts a FieldValue for the given stable_id, but ONLY if one doesn't
/// already exist. This means the first pointer wins — subsequent calls
/// with a different pointer for the same stable_id are silently ignored.
///
/// This is the core reason pointers must be stable: if the first render
/// passes pointer A and a later render passes pointer B (because the
/// backing array reallocated), the Field will still use pointer A.
fn insertValue(stable_id: []const u8, value: FieldValue) void {
    _ = field_values.get(stable_id) orelse {
        const stable_id_alloc = Vapor.arena(.persist).alloc(u8, stable_id.len) catch unreachable;
        @memcpy(stable_id_alloc, stable_id);
        field_values.put(stable_id_alloc, value) catch unreachable;
        focus_states.?.put(stable_id_alloc, false) catch unreachable;
    };
}

/// Creates a new managed FieldValue (with its own persist-allocated backing)
/// for fields that don't pass an external `.value` pointer.
/// Only allocates on the first call for a given stable_id; returns the
/// cached value on subsequent calls.
fn createValue(stable_id: []const u8, field_type: FieldType, default_value: ?DefaultValue) FieldValue {
    return field_values.get(stable_id) orelse {
        const stable_id_alloc = Vapor.arena(.persist).alloc(u8, stable_id.len) catch unreachable;
        @memcpy(stable_id_alloc, stable_id);
        return switch (field_type) {
            .string, .cvv, .expiry => {
                const string_field = Vapor.arena(.persist).create([]const u8) catch unreachable;
                string_field.* = if (default_value) |default| default.string else "";
                const value = FieldValue{ .string = string_field };
                field_values.put(stable_id_alloc, value) catch unreachable;
                focus_states.?.put(stable_id_alloc, false) catch unreachable;
                return value;
            },
            .credit_card => {
                const string_field = Vapor.arena(.persist).create([]const u8) catch unreachable;
                var formatted: []const u8 = "";
                if (default_value) |default| {
                    formatted = default.string;
                    var buf: [32]u8 = undefined;
                    formatted = std.fmt.allocPrint(Vapor.arena(.frame), "{s}", .{formatCreditCard(default.string, buf[0..])}) catch unreachable;
                }
                string_field.* = formatted;
                const value = FieldValue{ .credit_card = string_field };
                field_values.put(stable_id_alloc, value) catch unreachable;
                focus_states.?.put(stable_id_alloc, false) catch unreachable;
                return value;
            },
            .password => {
                const string_field = Vapor.arena(.persist).create([]const u8) catch unreachable;
                string_field.* = if (default_value) |default| default.string else "";
                const value = FieldValue{ .password = string_field };
                field_values.put(stable_id_alloc, value) catch unreachable;
                focus_states.?.put(stable_id_alloc, false) catch unreachable;
                return value;
            },
            .email => {
                const string_field = Vapor.arena(.persist).create([]const u8) catch unreachable;
                string_field.* = if (default_value) |default| default.string else "";
                const value = FieldValue{ .email = string_field };
                field_values.put(stable_id_alloc, value) catch unreachable;
                focus_states.?.put(stable_id_alloc, false) catch unreachable;
                return value;
            },
            .number => {
                const int_field = Vapor.arena(.persist).create(i32) catch unreachable;
                int_field.* = if (default_value) |default| default.number else 0;
                const value = FieldValue{ .number = int_field };
                field_values.put(stable_id_alloc, value) catch unreachable;
                focus_states.?.put(stable_id_alloc, false) catch unreachable;
                return value;
            },
            .float => {
                const float_field = Vapor.arena(.persist).create(f32) catch unreachable;
                float_field.* = if (default_value) |default| default.float else 0;
                const value = FieldValue{ .float = float_field };
                field_values.put(stable_id_alloc, value) catch unreachable;
                focus_states.?.put(stable_id_alloc, false) catch unreachable;
                return value;
            },
            .telephone => {
                const telephone_field = Vapor.arena(.persist).create([]const u8) catch unreachable;
                telephone_field.* = if (default_value) |default| default.string else "";
                const value = FieldValue{ .telephone = telephone_field };
                field_values.put(stable_id_alloc, value) catch unreachable;
                focus_states.?.put(stable_id_alloc, false) catch unreachable;
                return value;
            },
        };
    };
}

fn checkLength(value: FieldValue) bool {
    switch (value) {
        .string, .telephone, .credit_card, .email, .password => |v| {
            if (v.*.len > 0) {
                return true;
            }
        },
        .number => |v| {
            if (v.* > 0) {
                return true;
            }
        },
        .float => |v| {
            if (v.* > 0) {
                return true;
            }
        },
        else => {},
    }
    return false;
}

fn destroy(stable_id: []const u8) void {
    _ = focus_states.?.fetchRemove(stable_id); // Don't early return

    const field_value = field_values.fetchRemove(stable_id) orelse return;
    Vapor.arena(.persist).free(field_value.key);

    // Destroy the inner allocated pointer
    switch (field_value.value) {
        .string => |ptr| Vapor.arena(.persist).destroy(ptr),
        .password => |ptr| Vapor.arena(.persist).destroy(ptr),
        .email => |ptr| Vapor.arena(.persist).destroy(ptr),
        .credit_card => |ptr| Vapor.arena(.persist).destroy(ptr),
        .telephone => |ptr| Vapor.arena(.persist).destroy(ptr),
        .number => |ptr| Vapor.arena(.persist).destroy(ptr),
        .bool => |ptr| Vapor.arena(.persist).destroy(ptr),
        .float => |ptr| Vapor.arena(.persist).destroy(ptr),
    }
}

// ============================================================================
// Format Helpers
// ============================================================================

/// Format credit card: "1234567890123456" -> "1234 5678 9012 3456"
pub fn formatCreditCard(input: []const u8, buf: []u8) []u8 {
    var digits: [16]u8 = undefined;
    var digit_count: usize = 0;

    for (input) |c| {
        if (c >= '0' and c <= '9') {
            if (digit_count < 16) {
                digits[digit_count] = c;
                digit_count += 1;
            }
        }
    }

    var out_idx: usize = 0;
    for (digits[0..digit_count], 0..) |c, i| {
        if (i > 0 and i % 4 == 0) {
            buf[out_idx] = ' ';
            out_idx += 1;
        }
        buf[out_idx] = c;
        out_idx += 1;
    }

    return buf[0..out_idx];
}

pub fn formatPhone(input: []const u8, buf: []u8) []u8 {
    var digits: [10]u8 = undefined;
    var digit_count: usize = 0;

    for (input) |c| {
        if (c >= '0' and c <= '9') {
            if (digit_count < 10) {
                digits[digit_count] = c;
                digit_count += 1;
            }
        }
    }

    var out_idx: usize = 0;

    if (digit_count >= 1) {
        buf[out_idx] = '(';
        out_idx += 1;
    }

    for (digits[0..@min(digit_count, 3)]) |c| {
        buf[out_idx] = c;
        out_idx += 1;
    }

    if (digit_count >= 3) {
        buf[out_idx] = ')';
        out_idx += 1;
        buf[out_idx] = ' ';
        out_idx += 1;
    }

    if (digit_count > 3) {
        for (digits[3..@min(digit_count, 6)]) |c| {
            buf[out_idx] = c;
            out_idx += 1;
        }
    }

    if (digit_count >= 6) {
        buf[out_idx] = '-';
        out_idx += 1;
    }

    if (digit_count > 6) {
        for (digits[6..digit_count]) |c| {
            buf[out_idx] = c;
            out_idx += 1;
        }
    }

    return buf[0..out_idx];
}

// ============================================================================
// Input Callbacks
// ============================================================================

pub fn creditCardCallback(callback: Callback, evt: *Vapor.Event) void {
    const credit_card_buf = callback.value.credit_card;
    credit_card_buf.* = evt.text();
    const text = evt.text();
    if (text.len == 0) return;
    if (text.len > 16) return;
    var buf: [32]u8 = undefined;
    const formatted = formatCreditCard(evt.text(), buf[0..]);
    credit_card_buf.* = Vapor.fmtln("{s}", .{formatted});
}

fn telephoneCallback(callback: Callback, evt: *Vapor.Event) void {
    const telephone_buf = callback.value.telephone;
    telephone_buf.* = evt.text();
    const text = evt.text();
    if (text.len == 0) return;
    if (text.len > 10) return;
    var buf: [32]u8 = undefined;
    const formatted = formatPhone(evt.text(), buf[0..]);
    telephone_buf.* = Vapor.fmtln("{s}", .{formatted});
    if (callback.on_change) |on_change| {
        on_change(evt);
    }
}

fn stringCallback(callback: Callback, evt: *Vapor.Event) void {
    const string_buf = callback.value.string;
    const text = evt.text();
    string_buf.* = text;

    if (callback.on_change) |on_change| {
        on_change(evt);
    }
}

fn stringEnterCallback(callback: Callback, evt: *Vapor.Event) void {
    const key = evt.key();
    if (std.mem.eql(u8, key, "Enter")) {
        evt.preventDefault();
        evt.stopPropagation();
        if (callback.on_enter) |on_enter| {
            on_enter(evt);
        }
    }
}

fn passwordCallback(callback: Callback, evt: *Vapor.Event) void {
    const password_buf = callback.value.password;
    const text = evt.text();
    password_buf.* = text;

    if (callback.on_change) |on_change| {
        on_change(evt);
    }
}

fn emailCallback(callback: Callback, evt: *Vapor.Event) void {
    const email_buf = callback.value.email;
    const text = evt.text();
    email_buf.* = text;

    if (callback.on_change) |on_change| {
        on_change(evt);
    }
}

fn numberCallback(callback: Callback, evt: *Vapor.Event) void {
    const number_buf = callback.value.number;
    const number = evt.number() catch 0;
    number_buf.* = number;

    if (callback.on_change) |on_change| {
        on_change(evt);
    }
}

fn floatCallback(callback: Callback, evt: *Vapor.Event) void {
    const float_buf = callback.value.float;
    const float = evt.float() catch 0;
    float_buf.* = float;

    if (callback.on_change) |on_change| {
        on_change(evt);
    }
}

// ============================================================================
// Internal Rendering Helpers
// ============================================================================

fn getFieldType(field_value: FieldType) Vapor.Types.InputTypes {
    return switch (field_value) {
        .string => .string,
        .number => .int,
        .password => .password,
        .email => .email,
        .credit_card => .string,
        .telephone => .string,
        .float => .float,
        else => .string,
    };
}

fn getFieldTypeFromValue(field_value: FieldValue) FieldType {
    return switch (field_value) {
        .email => .email,
        .string => .string,
        .telephone => .telephone,
        .number => .number,
        .password => .password,
        .credit_card => .credit_card,
        .float => .float,
        else => .string,
    };
}

fn Container() Vapor.Builder(.pure) {
    return Stack()
        .width(.percent(100));
}

fn ErasedField(field: Field, field_id: []const u8) Vapor.TextFieldBuilder(.pure) {
    const field_type = getFieldType(field.type);

    return TextField(field_type)
        .id(field_id)
        .fieldName(field.field_name)
        .height(.percent(100))
        .padding(.horizontal(12))
        .outline(.none)
        .background(.transparent)
        .fontFamily(default_font_family)
        .font(14, 300, .palette(.text_color));
}

fn renderLabel(
    label: []const u8,
    label_left: f32,
    trans: f32,
    scale: f32,
    z_index: f32,
    text_color: Vapor.Types.Color,
    background: Vapor.Types.Background,
) Vapor.BuilderClose(.pure) {
    return Label(label)
        .background(background)
        .pos(.{ .left = .px(label_left), .type = .absolute, .top = if (trans == -50) .percent(50) else .percent(0) })
        .padding(.horizontal(2))
        .transition(.{
            .properties = &.{ .transform, .left, .top },
            .duration = 100,
            .timing = .easeInOut,
        })
        .font(14, 300, text_color)
        .inlineStyle("transform: translateY({d}%) scale({d}); z-index: {d}; text-align: center;", .{ -50, scale, z_index })
        .fontFamily(default_font_family);
}

// ============================================================================
// Public API: render() — standalone usage
// ============================================================================
//
// Usage:
//   // `my_name` must be a module-level var, NOT a local or array element.
//   var my_name: []const u8 = "";
//   Field.render(.{ .label = "Name", .value = .{ .string = &my_name } });

pub fn render(field: Field) void {
    const container = Container();
    const stable_id = container.getUUID();
    var value: FieldValue = undefined;
    if (field.value) |v| {
        insertValue(stable_id, v);
        value = v;
    } else {
        value = createValue(stable_id, field.type, field.default_value);
    }
    var field_type = field.type;
    if (field.value) |v| {
        field_type = getFieldTypeFromValue(v);
    }

    // 1. Check focus state
    const is_focused = if (focus_states) |fs| fs.get(stable_id) orelse blk: {
        std.log.info("stable_id {s} doesnt exist", .{stable_id});
        break :blk false;
    } else blk: {
        break :blk false;
    };

    const background = field.background;
    // 2. Animation / Style variables
    const trans: f32 = if (is_focused or field.trans_label or checkLength(value) or field.placeholder != null) -150 else -50;
    const scale: f32 = if (is_focused or field.trans_label or checkLength(value) or field.placeholder != null) 0.9 else 1;
    const label_left: f32 = if (is_focused or field.trans_label) 12 + 12 else 12;

    const z_index: f32 = if (is_focused) 10 else 0;
    const text_color: Vapor.Types.Color = if (is_focused) .palette(.tint) else .transparentizeHex(.palette(.text_color), 0.5);

    container
        .height(.px(36))
        .spacing(8)
        .pos(.relative)
        .border(.round(if (is_focused) .palette(.tint) else .palette(.border_color_light), .all(12)))
        .background(background)
        .shadow(.{
            .color = if (is_focused) .transparentizeHex(.palette(.tint), 0.2) else .transparent,
            .spread = 3,
        })
        .children({
        const field_id = Vapor.fmtln("{s}_{s}", .{ @tagName(field_type), stable_id });
        var label_component: ?Vapor.BuilderClose(.pure) = null;
        if (field.label) |label| {
            label_component = renderLabel(label, label_left, trans, scale, z_index, text_color, background);
            label_component.?.fieldName(field_id).end();
        }

        const text_field: Vapor.TextFieldBuilder(.pure) = ErasedField(field, field_id);

        // 3. Render the appropriate input type
        switch (field_type) {
            .string => {
                text_field
                    .pos(.absolute)
                    .onEventCtx(.focus, handleFocus, .{stable_id})
                    .onEventCtx(.blur, handleBlur, .{stable_id})
                    .onEventCtx(.input, stringCallback, .{Callback{ .value = value, .on_change = field.on_change }})
                    .onEventCtx(.keydown, stringEnterCallback, .{Callback{ .value = value, .on_enter = field.on_enter }})
                    .border(.none)
                    .width(.percent(100))
                    .val(value.string)
                    .placeholder(if (field.placeholder) |placeholder| placeholder.string else "")
                    .end();
            },
            .telephone => {
                text_field
                    .pos(.absolute)
                    .onEventCtx(.focus, handleFocus, .{stable_id})
                    .onEventCtx(.blur, handleBlur, .{stable_id})
                    .border(.none)
                    .width(.percent(100))
                    .onEventCtx(.input, telephoneCallback, .{Callback{ .value = value, .on_change = field.on_change }})
                    .val(value.telephone)
                    .placeholder(if (field.placeholder) |placeholder| placeholder.string else "")
                    .end();
            },
            .credit_card => {
                text_field
                    .pos(.absolute)
                    .onEventCtx(.focus, handleFocus, .{stable_id})
                    .onEventCtx(.blur, handleBlur, .{stable_id})
                    .border(.none)
                    .width(.percent(100))
                    .onEventCtx(.input, creditCardCallback, .{Callback{ .value = value, .on_change = field.on_change }})
                    .val(value.credit_card)
                    .config(.{ .max = 19 })
                    .placeholder(if (field.placeholder) |placeholder| placeholder.string else "")
                    .end();
            },
            .email => {
                text_field
                    .pos(.absolute)
                    .onEventCtx(.focus, handleFocus, .{stable_id})
                    .onEventCtx(.blur, handleBlur, .{stable_id})
                    .width(.percent(100))
                    .onEventCtx(.input, emailCallback, .{Callback{ .value = value, .on_change = field.on_change }})
                    .border(.none)
                    .val(value.email)
                    .placeholder(if (field.placeholder) |placeholder| placeholder.string else "")
                    .end();
            },
            .password => {
                text_field
                    .pos(.absolute)
                    .onEventCtx(.focus, handleFocus, .{stable_id})
                    .onEventCtx(.blur, handleBlur, .{stable_id})
                    .width(.percent(100))
                    .onEventCtx(.input, passwordCallback, .{Callback{ .value = value, .on_change = field.on_change }})
                    .border(.none)
                    .val(value.password)
                    .placeholder(if (field.placeholder) |placeholder| placeholder.string else "")
                    .end();
            },
            .number => {
                text_field
                    .pos(.absolute)
                    .onEventCtx(.focus, handleFocus, .{stable_id})
                    .onEventCtx(.blur, handleBlur, stable_id)
                    .border(.none)
                    .width(.percent(100))
                    .onEventCtx(.input, numberCallback, .{Callback{ .value = value, .on_change = field.on_change }})
                    .border(.none)
                    .config(field.config)
                    .placeholder(if (field.placeholder) |placeholder| placeholder.number else 0)
                    .val(value.number)
                    .end();
            },
            .float => {
                text_field
                    .pos(.absolute)
                    .onEventCtx(.focus, handleFocus, .{stable_id})
                    .onEventCtx(.blur, handleBlur, stable_id)
                    .border(.none)
                    .width(.percent(100))
                    .onEventCtx(.input, floatCallback, .{Callback{ .value = value, .on_change = field.on_change }})
                    .border(.none)
                    .config(field.config)
                    .placeholder(if (field.placeholder) |placeholder| placeholder.float else 0)
                    .val(value.float)
                    .end();
            },
            else => {},
        }
    });
}

// ============================================================================
// Public API: create() + Component() — custom container usage
// ============================================================================
//
// Usage:
//   // `my_url` must be a module-level var, NOT a local or array element.
//   var my_url: []const u8 = "";
//
//   Field.create(.{
//       .label = "URL",
//       .value = .{ .string = &my_url },  // ← stable pointer
//       .on_change = onUrlChange,
//   }).Component(MyFieldComp);
//
// The `.value` pointer is stored once (on first render for this DOM node)
// and reused forever. If the pointer moves, you get undefined behavior.

pub fn create(field: Field) *Field {
    const container = Container();
    const stable_id = container.getUUID();
    const alloc_field = fields.get(stable_id) orelse blk: {
        const new_field = Vapor.arena(.persist).create(Field) catch unreachable;
        new_field.* = field;
        fields.put(stable_id, new_field) catch unreachable;
        break :blk new_field;
    };
    alloc_field._container = container;
    return alloc_field;
}

pub fn Component(field: *Field, component: *const fn (*Field) Vapor.Builder(.pure)) void {
    const container = field._container orelse return;
    const stable_id = container.getUUID();
    var value: FieldValue = undefined;
    if (field.value) |v| {
        // NOTE: insertValue only stores on first call for this stable_id.
        // The pointer inside `v` must remain valid for the lifetime of
        // this component. See module doc for safe patterns.
        insertValue(stable_id, v);
        value = v;
    } else {
        value = createValue(stable_id, field.type, field.default_value);
    }
    var field_type = field.type;
    if (field.value) |v| {
        field_type = getFieldTypeFromValue(v);
    }

    // 1. Check focus state
    const is_focused = if (focus_states) |fs| fs.get(stable_id) orelse blk: {
        std.log.info("stable_id {s} doesnt exist", .{stable_id});
        break :blk false;
    } else blk: {
        break :blk false;
    };

    const background = field.background;
    // 2. Animation / Style variables
    const trans: f32 = if (is_focused or field.trans_label or checkLength(value) or field.placeholder != null) -150 else -50;
    const scale: f32 = if (is_focused or field.trans_label or checkLength(value) or field.placeholder != null) 0.9 else 1;
    const label_left: f32 = if (is_focused or field.trans_label) 12 + 12 else 12;

    const z_index: f32 = if (is_focused) 10 else 0;
    const text_color: Vapor.Types.Color = if (is_focused) .palette(.tint) else .transparentizeHex(.palette(.text_color), 0.5);

    field.is_focused = is_focused;

    container
        .layout(.left_center)
        .width(.percent(100))
        .children({
        component(field).children({
            const field_id = Vapor.fmtln("{s}_{s}", .{ @tagName(field_type), stable_id });
            var label_component: ?Vapor.BuilderClose(.pure) = null;
            if (field.label) |label| {
                label_component = renderLabel(label, label_left, trans, scale, z_index, text_color, background);
                label_component.?.fieldName(field_id).end();
            }

            const text_field: Vapor.TextFieldBuilder(.pure) = ErasedField(field.*, field_id);

            // 3. Render the appropriate input type
            switch (field_type) {
                .string => {
                    text_field
                        .pos(.absolute)
                        .onEventCtx(.focus, handleFocus, .{stable_id})
                        .onEventCtx(.blur, handleBlur, .{stable_id})
                        .onEventCtx(.input, stringCallback, .{Callback{ .value = value, .on_change = field.on_change }})
                        .onEventCtx(.keydown, stringEnterCallback, .{Callback{ .value = value, .on_enter = field.on_enter }})
                        .border(.none)
                        .width(.percent(100))
                        .val(value.string)
                        .placeholder(if (field.placeholder) |placeholder| placeholder.string else "")
                        .end();
                },
                .telephone => {
                    text_field
                        .pos(.absolute)
                        .onEventCtx(.focus, handleFocus, .{stable_id})
                        .onEventCtx(.blur, handleBlur, .{stable_id})
                        .border(.none)
                        .width(.percent(100))
                        .onEventCtx(.input, telephoneCallback, .{Callback{ .value = value, .on_change = field.on_change }})
                        .val(value.telephone)
                        .placeholder(if (field.placeholder) |placeholder| placeholder.string else "")
                        .end();
                },
                .credit_card => {
                    text_field
                        .pos(.absolute)
                        .onEventCtx(.focus, handleFocus, .{stable_id})
                        .onEventCtx(.blur, handleBlur, .{stable_id})
                        .border(.none)
                        .width(.percent(100))
                        .onEventCtx(.input, creditCardCallback, .{Callback{ .value = value, .on_change = field.on_change }})
                        .val(value.credit_card)
                        .config(.{ .max = 19 })
                        .placeholder(if (field.placeholder) |placeholder| placeholder.string else "")
                        .end();
                },
                .email => {
                    text_field
                        .pos(.absolute)
                        .onEventCtx(.focus, handleFocus, .{stable_id})
                        .onEventCtx(.blur, handleBlur, .{stable_id})
                        .width(.percent(100))
                        .onEventCtx(.input, emailCallback, .{Callback{ .value = value, .on_change = field.on_change }})
                        .border(.none)
                        .val(value.email)
                        .placeholder(if (field.placeholder) |placeholder| placeholder.string else "")
                        .end();
                },
                .password => {
                    text_field
                        .pos(.absolute)
                        .onEventCtx(.focus, handleFocus, .{stable_id})
                        .onEventCtx(.blur, handleBlur, .{stable_id})
                        .width(.percent(100))
                        .onEventCtx(.input, passwordCallback, .{Callback{ .value = value, .on_change = field.on_change }})
                        .border(.none)
                        .val(value.password)
                        .placeholder(if (field.placeholder) |placeholder| placeholder.string else "")
                        .end();
                },
                .number => {
                    text_field
                        .pos(.absolute)
                        .onEventCtx(.focus, handleFocus, .{stable_id})
                        .onEventCtx(.blur, handleBlur, .{stable_id})
                        .border(.none)
                        .width(.percent(100))
                        .onEventCtx(.input, numberCallback, .{Callback{ .value = value, .on_change = field.on_change }})
                        .border(.none)
                        .config(field.config)
                        .placeholder(if (field.placeholder) |placeholder| placeholder.number else 0)
                        .val(value.number)
                        .end();
                },
                .float => {
                    text_field
                        .pos(.absolute)
                        .onEventCtx(.focus, handleFocus, .{stable_id})
                        .onEventCtx(.blur, handleBlur, .{stable_id})
                        .border(.none)
                        .width(.percent(100))
                        .onEventCtx(.input, floatCallback, .{Callback{ .value = value, .on_change = field.on_change }})
                        .border(.none)
                        .config(field.config)
                        .placeholder(if (field.placeholder) |placeholder| placeholder.float else 0)
                        .val(value.float)
                        .end();
                },
                else => {},
            }
        });
    });
}
