const std = @import("std");
const Config = @import("../config.zig").Config;
const prelogin_config = @import("config.zig");
const handoff = @import("../desktop/handoff.zig");
const server = @import("../net/server.zig");

fn envValue(environ: ?*const std.process.Environ.Map, key: []const u8) ?[]const u8 {
    if (environ) |map| {
        return map.get(key);
    }
    return null;
}

fn configPath(environ: ?*const std.process.Environ.Map) []const u8 {
    return envValue(environ, "ZYNC_PRELOGIN_CONFIG") orelse prelogin_config.default_path;
}

pub fn runGreeter(
    allocator: std.mem.Allocator,
    gpa: std.mem.Allocator,
    io: std.Io,
    environ: ?*const std.process.Environ.Map,
    user: []const u8,
    home: []const u8,
    dbus_address: ?[]const u8,
) !void {
    const path = configPath(environ);
    const pre = prelogin_config.Config.load(allocator, io, path) catch |err| {
        std.debug.print("zync: could not load pre-login config {s}: {s}\n", .{
            path,
            @errorName(err),
        });
        return err;
    };
    if (!handoff.isRemoteGreeter(allocator, io)) {
        std.debug.print("zync: not a remote GDM greeter session; skipping\n", .{});
        return;
    }
    const bus = dbus_address orelse {
        std.debug.print("zync: missing session bus address for greeter\n", .{});
        return error.MissingBusAddress;
    };
    var config = Config{
        .listen = pre.listen,
        .port = pre.port,
        .cert = pre.cert,
        .key = pre.key,
        .width = pre.width,
        .height = pre.height,
    };
    try config.validate();
    try server.runDirect(
        gpa,
        io,
        config,
        user,
        home,
        bus,
        .{ .credential_file = pre.credential },
        true,
    );
}

pub fn runUser(
    allocator: std.mem.Allocator,
    gpa: std.mem.Allocator,
    io: std.Io,
    environ: ?*const std.process.Environ.Map,
    user: []const u8,
    home: []const u8,
    dbus_address: ?[]const u8,
) !void {
    const path = configPath(environ);
    const pre = prelogin_config.Config.load(allocator, io, path) catch |err| {
        std.debug.print("zync: could not load pre-login config {s}: {s}\n", .{
            path,
            @errorName(err),
        });
        return err;
    };
    const bus = dbus_address orelse {
        std.debug.print("zync: missing session bus address for user server\n", .{});
        return error.MissingBusAddress;
    };
    var config = Config{
        .listen = pre.listen,
        .port = pre.port,
        .cert = "~/.config/zync/zync.pem",
        .key = "~/.config/zync/zync-key.pem",
        .width = pre.width,
        .height = pre.height,
    };
    try config.validate();
    try server.runDirect(
        gpa,
        io,
        config,
        user,
        home,
        bus,
        .pam,
        false,
    );
}
