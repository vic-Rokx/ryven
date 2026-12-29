const std = @import("std");
const Vapor = @import("vapor");
const build_options = @import("build_options");

/// The Google OAuth client sign-in uses (`-Dgoogle_client_id`).
pub const google_client_id = build_options.google_client_id;

/// Ryven.app's own server; void in the browser.
pub const MacServer = if (@hasDecl(build_options, "mac_origin")) @import("../mac/Server.zig") else void;

pub fn baseUrl() []const u8 {
    if (MacServer != void) return MacServer.base_url;
    return build_options.backend_base_url;
}

pub fn url(path: []const u8) []const u8 {
    const base = baseUrl();
    if (base.len == 0) return path;
    return std.fmt.allocPrint(Vapor.arena(.frame), "{s}{s}", .{ base, path }) catch unreachable;
}
