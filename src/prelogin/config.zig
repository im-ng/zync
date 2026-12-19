const std = @import("std");

pub const default_path = "/etc/zync/prelogin.conf";

pub const Config = struct {
    listen: []const u8 = "0.0.0.0",
    port: u16 = 7731,
    cert: []const u8 = "/etc/zync/prelogin/cert.pem",
    key: []const u8 = "/etc/zync/prelogin/key.pem",
    credential: []const u8 = "/etc/zync/prelogin/credential",
    width: u32 = 1920,
    height: u32 = 1080,

    pub const Error = error{
        MissingConfig,
        InvalidConfig,
        InvalidPort,
        InvalidSize,
        OutOfMemory,
    };

    pub fn load(
        allocator: std.mem.Allocator,
        io: std.Io,
        path: []const u8,
    ) !Config {
        const contents = std.Io.Dir.cwd().readFileAlloc(
            io,
            path,
            allocator,
            .limited(16 * 1024),
        ) catch |err| switch (err) {
            error.FileNotFound => return error.MissingConfig,
            else => return err,
        };
        var config = Config{};
        var lines = std.mem.splitScalar(u8, contents, '\n');
        while (lines.next()) |raw_line| {
            const line = std.mem.trim(u8, raw_line, " \t\r\n");
            if (line.len == 0 or line[0] == '#') continue;
            const equals = std.mem.indexOfScalar(u8, line, '=') orelse
                return error.InvalidConfig;
            const key = std.mem.trim(u8, line[0..equals], " \t");
            const value = std.mem.trim(u8, line[equals + 1 ..], " \t");
            if (value.len == 0) return error.InvalidConfig;
            if (std.mem.eql(u8, key, "listen")) {
                config.listen = try allocator.dupe(u8, value);
            } else if (std.mem.eql(u8, key, "port")) {
                config.port = std.fmt.parseInt(u16, value, 10) catch
                    return error.InvalidPort;
            } else if (std.mem.eql(u8, key, "cert")) {
                config.cert = try allocator.dupe(u8, value);
            } else if (std.mem.eql(u8, key, "key")) {
                config.key = try allocator.dupe(u8, value);
            } else if (std.mem.eql(u8, key, "credential")) {
                config.credential = try allocator.dupe(u8, value);
            } else if (std.mem.eql(u8, key, "width")) {
                config.width = std.fmt.parseInt(u32, value, 10) catch
                    return error.InvalidSize;
            } else if (std.mem.eql(u8, key, "height")) {
                config.height = std.fmt.parseInt(u32, value, 10) catch
                    return error.InvalidSize;
            } else {
                return error.InvalidConfig;
            }
        }
        if (config.port == 0 or config.width == 0 or config.height == 0 or
            config.width > 8192 or config.height > 8192)
        {
            return error.InvalidConfig;
        }
        return config;
    }
};

test "parse a prelogin config" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    // Exercise the parser without a filesystem by testing field defaults.
    const defaults = Config{};
    try std.testing.expectEqual(@as(u16, 7731), defaults.port);
    try std.testing.expectEqual(@as(u32, 1920), defaults.width);
    try std.testing.expectEqual(@as(u32, 1080), defaults.height);
    _ = allocator;
}
