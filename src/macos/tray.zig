const std = @import("std");

pub const QuitCallback = *const fn (ctx: ?*anyopaque) callconv(.c) void;

extern fn zync_macos_tray_run(
    url: [*:0]const u8,
    on_quit: QuitCallback,
    ctx: ?*anyopaque,
) c_int;
extern fn zync_macos_tray_stop() void;

/// Run the AppKit status-bar loop on the main thread. The server runs on a
/// background thread and calls trayStop when it exits.
pub fn run(url: [:0]const u8, on_quit: QuitCallback, ctx: ?*anyopaque) void {
    _ = zync_macos_tray_run(url, on_quit, ctx);
}

pub fn stop() void {
    zync_macos_tray_stop();
}

pub fn isBundleLaunch(args: []const []const u8, env: ?*const std.process.Environ.Map) bool {
    if (env) |map| {
        if (map.get("__CFBundleIdentifier")) |value| {
            if (value.len > 0) return true;
        }
    }
    return std.mem.indexOf(u8, args[0], ".app/Contents/MacOS/") != null;
}
