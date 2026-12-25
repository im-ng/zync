const std = @import("std");
const Config = @import("../config.zig").Config;
const server = @import("../net/server.zig");
const tray = @import("tray.zig");

const ServerTask = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    config: Config,
    user: []const u8,
    home: []const u8,
    dbus_address: ?[]const u8,

    fn run(self: *ServerTask) void {
        server.run(self.gpa, self.io, self.config, self.user, self.home, self.dbus_address) catch |err| {
            std.debug.print("zync: startup failed: {s}\n", .{@errorName(err)});
        };
        tray.stop();
    }
};

fn onQuit(_: ?*anyopaque) callconv(.c) void {
    server.requestShutdown();
}

/// Launch Zync from the app bundle: run the server on a background thread and
/// keep the AppKit status item on the main thread so LaunchServices sees a
/// normal menu-bar application instead of a bouncing dock icon.
pub fn run(
    gpa: std.mem.Allocator,
    allocator: std.mem.Allocator,
    io: std.Io,
    config: Config,
    user: []const u8,
    home: []const u8,
    dbus_address: ?[]const u8,
) !void {
    const scheme: []const u8 = if (config.insecure_http) "http" else "https";
    const host: []const u8 = if (std.mem.eql(u8, config.listen, "0.0.0.0") or
        std.mem.eql(u8, config.listen, "::") or config.listen.len == 0)
        "localhost"
    else
        config.listen;
    const url = try std.fmt.allocPrintSentinel(
        allocator,
        "{s}://{s}:{d}/",
        .{ scheme, host, config.port },
        0,
    );
    defer allocator.free(url);

    var task = ServerTask{
        .gpa = gpa,
        .io = io,
        .config = config,
        .user = user,
        .home = home,
        .dbus_address = dbus_address,
    };
    const thread = try std.Thread.spawn(.{}, ServerTask.run, .{&task});
    tray.run(url, onQuit, null);
    thread.join();
}

test "bundle launch detection accepts app paths and bundle env" {
    const args = [_][]const u8{"/Applications/Zync.app/Contents/MacOS/zync"};
    try std.testing.expect(tray.isBundleLaunch(&args, null));
    const plain = [_][]const u8{"./zig-out/bin/zync"};
    try std.testing.expect(!tray.isBundleLaunch(&plain, null));
}
