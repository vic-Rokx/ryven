const std = @import("std");
const Vapor = @import("vapor");
const Stack = Vapor.Stack;
const Text = Vapor.Text;
const Box = Vapor.Box;
const Icon = Vapor.Icon;
const JsonEditor = @import("JsonEditor.zig");
const ButtonCtx = Vapor.CtxButton;
const Opaque = @import("../../components/Opaque.zig");
const PopOver = Opaque.PopOver;
const Select = Opaque.Select;
const Theme = @import("../acorn/Dashboard.zig").Theme;
const Tabs = Opaque.Tabs;

var view: View = .global;

var options: Select(Vapor.Kit.Methods) = undefined;

const SendOptions = enum {
    send,
    send_on_delay,
    send_interval,
};

var send_options: Select(SendOptions) = undefined;

const View = enum {
    global,
    multi,

    pub fn label(self: View) []const u8 {
        return switch (self) {
            .global => "Global",
            .multi => "Multi",
        };
    }
};

var editors: std.StringHashMap(*JsonEditor) = undefined;
var global_editor: JsonEditor = undefined;
pub fn init() void {
    Vapor.Page(.{ .route = "/router" }, render, null);
    editors = std.StringHashMap(*JsonEditor).init(Vapor.arena(.persist));
    global_editor = JsonEditor.init();
    for (routes) |route| {
        for (route.routes) |url| {
            const editor = Vapor.arena(.persist).create(JsonEditor) catch unreachable;
            editor.* = JsonEditor.init();
            editors.put(Vapor.fmtArena("{s}-{s}", .{ @tagName(route.method), url }, .persist), editor) catch unreachable;
        }
    }

    options = .fromItems(&.{
        .{ .value = Vapor.Kit.Methods.GET, .label = "GET" },
        .{ .value = Vapor.Kit.Methods.POST, .label = "POST" },
        .{ .value = Vapor.Kit.Methods.PUT, .label = "PUT" },
        .{ .value = Vapor.Kit.Methods.DELETE, .label = "DELETE" },
    });
    options.trigger = "Method";

    options.border = .sharp(.tblr(1, 1, 1, 1), .palette(.border_color_light));
    options.selected_border = .sharp(.tblr(1, 1, 1, 1), .palette(.tint));
    options.shadow = .{ .color = .transparent };

    send_options = .fromItems(&.{
        .{ .value = SendOptions.send, .label = "Send" },
        .{ .value = SendOptions.send_on_delay, .label = "On Delay" },
        .{ .value = SendOptions.send_interval, .label = "Interval" },
    });
    send_options.trigger = "Send";

    send_options.border = .sharp(.tblr(1, 1, 1, 1), .palette(.border_color_light));
    send_options.selected_border = .sharp(.tblr(1, 1, 1, 1), .palette(.tint));
    send_options.shadow = .{ .color = .transparent };
}

fn Editor(method: Method, route: []const u8) void {
    Stack().width(.percent(48)).children({
        Text(route).font(16, 300, .palette(.text_color)).end();
        const editor = editors.get(Vapor.fmtln("{s}-{s}", .{ @tagName(method), route })) orelse unreachable;
        editor.render();
    });
}

const Method = enum {
    GET,
    POST,
    PUT,
    DELETE,
};

const Routes = struct {
    method: Method,
    routes: []const []const u8,
    show: bool = true,
};

var routes = [_]Routes{
    .{
        .method = .GET,
        .routes = &.{
            "/api/v1/users",
            "/api/v1/users/{id}",
            "/api/v1/users/{id}/posts",
            "/api/v1/users/{id}/posts/{post_id}",
            "/api/v1/likes",
            "/api/v1/likes/{id}",
        },
    },
    .{
        .method = .POST,
        .routes = &.{
            "/api/v1/posts",
            "/api/v1/posts/{id}",
            "/api/v1/posts/{id}/comments",
            "/api/v1/posts/{id}/comments/{comment_id}",
            "/api/v1/comments",
            "/api/v1/comments/{id}",
            "/api/v1/comments/{id}/replies",
            "/api/v1/comments/{id}/replies/{reply_id}",
            "/api/v1/replies",
            "/api/v1/replies/{id}",
            "/api/v1/replies/{id}/likes",
            "/api/v1/replies/{id}/likes/{like_id}",
        },
    },
    .{
        .method = .PUT,
        .routes = &.{
            "/api/v1/users/{id}",
            "/api/v1/posts/{id}",
            "/api/v1/posts/{id}/comments/{comment_id}",
            "/api/v1/comments/{id}",
            "/api/v1/comments/{id}/replies/{reply_id}",
            "/api/v1/replies/{id}",
            "/api/v1/replies/{id}/likes/{like_id}",
        },
    },
    .{
        .method = .DELETE,
        .routes = &.{
            "/api/v1/users/{id}",
            "/api/v1/posts/{id}",
            "/api/v1/posts/{id}/comments/{comment_id}",
            "/api/v1/comments/{id}",
            "/api/v1/comments/{id}/replies/{reply_id}",
            "/api/v1/replies/{id}",
            "/api/v1/replies/{id}/likes/{like_id}",
        },
    },
};

fn toggleRoute(route: *Routes) void {
    route.show = !route.show;
}

fn Panel(route: *Routes) void {
    const title = @tagName(route.method);
    const method_routes = route.routes;
    Vapor.Section()
        .id(Vapor.fmtln("panel-{s}", .{title}))
        .direction(.column)
        .width(.expand)
        .spacing(32)
        .children({
        Box()
            .layout(.x_between_center)
            .border(.bottom(1, .palette(.border_color_light)))
            .padding(.horizontal(16))
            .items(.{
            Text(title)
                .font(32, 100, .palette(.text_color)),
            ButtonCtx(toggleRoute, .{route})
                .pointer()
                .children({
                Vapor.Icon(if (!route.show) .eye_slash else .eye)
                    .font(24, 300, .palette(.text_color))
                    .end();
            }),
        });
        if (route.show) {
            Box()
                .width(.percent(100))
                .pl(16)
                .layout(.top_left).items(.{
                Box()
                    .width(.percent(100))
                    .wrap(.wrap)
                    .spacing(16)
                    .items(.{
                    for (method_routes) |method_route| {
                        Editor(route.method, method_route);
                    },
                }),
            });
        }
    });
}

fn navToRoute(method: Method) void {
    std.log.info("navToRoute {any}", .{method});
    Vapor.Kit.navigate(Vapor.fmtln("/router/#panel-{s}", .{@tagName(method)}));
}

fn Response() void {
    Box().width(.percent(100)).height(.expand).children({
        var index: usize = 0;
        Box()
            .width(.percent(100))
            .height(.px(32))
            .layout(.left_center)
            .border(.bottom(1, .palette(.border_color_light)))
            .padding(.horizontal(16))
            .spacing(32)
            .children({
            Text("Response")
                .font(18, 100, .palette(.text_color)).end();
            index = Tabs.create("reponse-tabs", &.{ "Preview", "Headers", "Cookies" })
                .Trigger(TabButton);
        });
        switch (index) {
            0 => {
                Stack()
                    .width(.expand)
                    .height(.expand)
                    .spacing(16)
                    .children({});
            },
            else => {},
        }
    });
}

fn TabButton(_: *Tabs, name: []const u8, is_active: bool) void {
    Box()
        .inlineStyle("min-width: 80px;", .{})
        .width(.expand)
        .layout(.x_between_center)
        .children({
        Vapor.TextFmt("{{{s}}}", .{Vapor.utils.toLowerCase(name, .frame)})
            .ellipsis(.dot)
            .pointer()
            .fontFamily("IBM Plex Sans,monospace")
            .font(16, 300, if (is_active) Theme.text else Theme.text_secondary)
            .end();
        // Vapor.ButtonCtx(closeTab, .{name})
        //     .size(.px(24))
        //     .pointer()
        //     .textColor(.palette(.border_color_light))
        //     .hover(.{ .text_color = .palette(.text_color) })
        //     .children({
        //     Icon(.x_lg)
        //         .fontSize(14)
        //         .end();
        // });
    });
}

const fetch = Vapor.Kit.Fetch.fetch;

var current_path: []const u8 = "/json_test";
fn sendRequest() void {
    const method = options.selectedItem() orelse return;
    const route = Vapor.fmtln("http://localhost:8080{s}", .{current_path});
    fetch(route, .{ .method = method.value, .body = global_editor.text })
        .handle(handleResponse);
}

fn handleResponse(response: Vapor.Kit.Response) void {
    switch (response) {
        .Ok => |resp| handleSuccess(resp),
        .Err => |resp| handleError(resp),
    }
}

fn handleError(_: Vapor.Kit.ErrResponse) void {}

fn handleSuccess(_: Vapor.Kit.OkResponse) void {}

fn render() void {
    Box()
        .width(.percent(100))
        .height(.percent(100))
        .scroll(.none())
        .children({
        Stack()
            .width(.percent(16))
            .height(.percent(100))
            .spacing(16)
            .items(.{
            Box()
                .layout(.x_between_center)
                .direction(.column)
                .height(.percent(100))
                .border(.right(1, .palette(.border_color_light)))
                .children({
                Text("Routes")
                    .pl(16)
                    .border(.bottom(1, .palette(.border_color_light)))
                    .font(32, 100, .palette(.text_color)).end();
                Stack()
                    .padding(.all(16))
                    .height(.expand)
                    .spacing(8)
                    .children({
                    for (std.enums.values(Method)) |value| {
                        ButtonCtx(navToRoute, .{value})
                            .role(.tab) // accessibility
                            .tabIndex(0) // keyboard focusable
                            .width(.expand)
                            .border(.simple(.palette(.text_color)))
                            .padding(.xy(12, 8))
                            .textColor(.palette(.text_color))
                            .layout(.left_center)
                            .pointer()
                            .textColor(.palette(.text_color))
                            .hover(.{
                                .background = .palette(.tint),
                                .text_color = .palette(.background),
                            })
                            .children({
                            Box()
                                .spacing(4)
                                .layout(.left_center)
                                .width(.expand)
                                .children({
                                Icon(.sign_turn_slight_right)
                                    .fontSize(14)
                                    .end();
                                Text(@tagName(value))
                                    .fontSize(14)
                                    .fontFamily("IBM Plex Mono,monospace")
                                    .end();
                            });
                        });
                    }
                });
            }),
        });
        if (view == .multi) {
            Stack()
                .width(.expand)
                .height(.percent(100))
                .scroll(.scroll_y())
                .spacing(64)
                .children({
                for (&routes) |*route| {
                    Panel(route);
                }
            });
        } else {
            Stack()
                .width(.expand)
                .height(.percent(100))
                .children({
                Box()
                    .layout(.x_between_center)
                    .width(.percent(100))
                    .border(.bottom(1, .palette(.border_color_light)))
                    .padding(.horizontal(16))
                    .items(.{
                    Text("Global")
                        .font(32, 100, .palette(.text_color)),
                    Box().width(.percent(20)).spacing(8).items(.{
                        options.render(),
                        send_options.render(),
                        ButtonCtx(sendRequest, .{})
                            .size(.px(36))
                            .background(.palette(.tint))
                            .duration(100)
                            .pointer()
                            .hover(.{ .background = .hex("#222160"), .text_color = .white })
                            .children({
                            Icon(.send).font(18, 300, .palette(.background)).end();
                        }),
                    }),
                });

                global_editor.render();
                Response();
            });
        }
    });
}
