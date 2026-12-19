const std = @import("std");
const Config = @import("config.zig").Config;
const GpuMode = @import("config.zig").GpuMode;
const VideoMode = @import("config.zig").VideoMode;

pub const Command = enum {
    run,
    probe,
    auth_check,
    doctor,
    systemd_unit,
    prelogin_greeter,
    prelogin_user,
    credential_hash,
    help,
    version,
};

pub const Parsed = struct {
    command: Command = .run,
    config: Config = .{},
    probe_out: ?[]const u8 = null,
};

pub const ParseError = error{
    UnknownCommand,
    UnknownFlag,
    MissingValue,
    InvalidPort,
    InvalidBitrate,
    InvalidFps,
    InvalidSize,
    InvalidGpuMode,
    InvalidVideoMode,
    InsecureHttpNeedsLoopback,
    OutOfMemory,
};

/// Read flags and subcommands. `argv` includes the program name at index 0.
/// The environment is optional so tests can parse without a process environment.
pub fn parse(
    allocator: std.mem.Allocator,
    argv: []const []const u8,
    environ: ?*const std.process.Environ.Map,
) ParseError!Parsed {
    var result = Parsed{};
    if (environ) |env| {
        if (env.get("ZYNC_LISTEN")) |v| {
            result.config.listen = try dupe(allocator, v);
        }
        if (env.get("ZYNC_CERT")) |v| {
            result.config.cert = try dupe(allocator, v);
        }
        if (env.get("ZYNC_KEY")) |v| {
            result.config.key = try dupe(allocator, v);
        }
    }
    if (environ) |env| {
        if (env.get("ZYNC_PORT")) |v| {
            result.config.port = std.fmt.parseInt(u16, v, 10) catch return error.InvalidPort;
        }
        if (env.get("ZYNC_MAX_BITRATE")) |v| {
            result.config.max_bitrate =
                std.fmt.parseInt(u32, v, 10) catch return error.InvalidBitrate;
        }
        if (env.get("ZYNC_FPS")) |v| {
            result.config.fps = std.fmt.parseInt(u8, v, 10) catch return error.InvalidFps;
        }
        if (env.get("ZYNC_GPU")) |v| {
            result.config.gpu =
                std.meta.stringToEnum(GpuMode, v) orelse return error.InvalidGpuMode;
        }
        if (env.get("ZYNC_VIDEO")) |v| {
            result.config.video =
                std.meta.stringToEnum(VideoMode, v) orelse return error.InvalidVideoMode;
        }
        if (env.get("ZYNC_DEBUG")) |v| {
            result.config.debug = std.mem.eql(u8, v, "1") or
                std.ascii.eqlIgnoreCase(v, "true");
        }
    }

    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (std.mem.eql(u8, arg, "--help") or
            std.mem.eql(u8, arg, "-h") or
            std.mem.eql(u8, arg, "help"))
        {
            result.command = .help;
            continue;
        }
        if (std.mem.eql(u8, arg, "--version")) {
            result.command = .version;
            continue;
        }
        if (std.mem.eql(u8, arg, "probe")) {
            result.command = .probe;
            continue;
        }
        if (std.mem.eql(u8, arg, "auth")) {
            if (i + 1 >= argv.len or !std.mem.eql(u8, argv[i + 1], "check")) {
                return error.UnknownCommand;
            }
            i += 1;
            result.command = .auth_check;
            continue;
        }
        if (std.mem.eql(u8, arg, "doctor")) {
            result.command = .doctor;
            continue;
        }
        if (std.mem.eql(u8, arg, "systemd-unit")) {
            result.command = .systemd_unit;
            continue;
        }
        if (std.mem.eql(u8, arg, "prelogin-greeter")) {
            result.command = .prelogin_greeter;
            continue;
        }
        if (std.mem.eql(u8, arg, "prelogin-user")) {
            result.command = .prelogin_user;
            continue;
        }
        if (std.mem.eql(u8, arg, "credential-hash")) {
            result.command = .credential_hash;
            continue;
        }
        if (std.mem.eql(u8, arg, "--insecure-http")) {
            result.config.insecure_http = true;
            continue;
        }
        if (std.mem.eql(u8, arg, "--debug")) {
            result.config.debug = true;
            continue;
        }

        // Every remaining flag takes one value, which may start with a dash.
        if (i + 1 >= argv.len) {
            return error.MissingValue;
        }
        i += 1;
        const value = argv[i];
        if (std.mem.eql(u8, arg, "--listen")) {
            result.config.listen = try dupe(allocator, value);
        } else if (std.mem.eql(u8, arg, "--port")) {
            result.config.port = std.fmt.parseInt(u16, value, 10) catch return error.InvalidPort;
        } else if (std.mem.eql(u8, arg, "--cert")) {
            result.config.cert = try dupe(allocator, value);
        } else if (std.mem.eql(u8, arg, "--key")) {
            result.config.key = try dupe(allocator, value);
        } else if (std.mem.eql(u8, arg, "--max-bitrate")) {
            result.config.max_bitrate =
                std.fmt.parseInt(u32, value, 10) catch return error.InvalidBitrate;
        } else if (std.mem.eql(u8, arg, "--fps")) {
            result.config.fps = std.fmt.parseInt(u8, value, 10) catch return error.InvalidFps;
        } else if (std.mem.eql(u8, arg, "--gpu")) {
            result.config.gpu =
                std.meta.stringToEnum(GpuMode, value) orelse return error.InvalidGpuMode;
        } else if (std.mem.eql(u8, arg, "--video")) {
            result.config.video =
                std.meta.stringToEnum(VideoMode, value) orelse return error.InvalidVideoMode;
        } else if (std.mem.eql(u8, arg, "--out")) {
            result.probe_out = try dupe(allocator, value);
        } else {
            return error.UnknownFlag;
        }
    }

    // Flags such as `--port` are only valid on `run`; a typo must not silently
    // change a diagnostic command.
    if (result.command != .run and result.probe_out == null and
        (result.config.port != 7731 or !std.mem.eql(u8, result.config.listen, "0.0.0.0")))
    {
        return error.UnknownFlag;
    }
    try result.config.validate();
    return result;
}

fn dupe(allocator: std.mem.Allocator, value: []const u8) ParseError![]const u8 {
    return allocator.dupe(u8, value) catch error.OutOfMemory;
}

test {
    _ = @import("config.zig");
}

pub const help_text =
    \\zync — a local remote desktop server on the web
    \\
    \\Usage:
    \\  zync [flags]
    \\  zync probe [--out FILE]
    \\  zync auth check
    \\  zync doctor
    \\  zync systemd-unit
    \\
    \\Flags:
    \\  --listen ADDRESS      Address to listen on (default 0.0.0.0)
    \\  --port PORT           Port (default 7731)
    \\  --cert FILE           mkcert certificate
    \\  --key FILE            mkcert private key
    \\  --max-bitrate KBIT    Highest video bitrate (default 12000)
    \\  --fps N               Target frame rate (default 60)
    \\  --gpu MODE            auto, vaapi, nvenc, or cpu (default cpu; used
    \\                        with --video h264; cpu selects OpenH264
    \\                        software; auto/vaapi/nvenc are hardware-only)
    \\  --video MODE          h264, vp9, vp8, or tiles (default h264;
    \\                        OpenH264 software encoding; vp8 is the
    \\                        lower-memory libvpx path; no automatic fallback)
    \\  --insecure-http       Plain HTTP on a loopback address, for development
    \\  --debug               Print per-second streaming diagnostics
    \\
    \\Every flag can also be set with its ZYNC_ environment variable.
    \\
;

test "default command is run on port 7731 with OpenH264" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const parsed = try parse(arena.allocator(), &.{"zync"}, null);
    try std.testing.expectEqual(.run, parsed.command);
    try std.testing.expectEqual(7731, parsed.config.port);
    try std.testing.expectEqual(.h264, parsed.config.video);
    try std.testing.expectEqual(.cpu, parsed.config.gpu);
}

test "flags and subcommands parse" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const parsed = try parse(arena.allocator(), &.{ "zync", "probe", "--out", "/tmp/a.ppm" }, null);
    try std.testing.expectEqual(.probe, parsed.command);
    try std.testing.expectEqualStrings("/tmp/a.ppm", parsed.probe_out.?);
}

test "auth check parses as two words" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const parsed = try parse(arena.allocator(), &.{ "zync", "auth", "check" }, null);
    try std.testing.expectEqual(.auth_check, parsed.command);
}

test "vp9 and vp8 video modes parse" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const vp9 = try parse(arena.allocator(), &.{ "zync", "--video", "vp9" }, null);
    try std.testing.expectEqual(.vp9, vp9.config.video);
    const vp8 = try parse(arena.allocator(), &.{ "zync", "--video", "vp8" }, null);
    try std.testing.expectEqual(.vp8, vp8.config.video);
}

test "bad input is rejected" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    try std.testing.expectError(
        error.InvalidPort,
        parse(allocator, &.{ "zync", "--port", "x" }, null),
    );
    try std.testing.expectError(
        error.UnknownFlag,
        parse(allocator, &.{ "zync", "--nope", "1" }, null),
    );
    try std.testing.expectError(
        error.MissingValue,
        parse(allocator, &.{ "zync", "--port" }, null),
    );
}

test "h264 with OpenH264 cpu mode parses" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const parsed = try parse(
        arena.allocator(),
        &.{ "zync", "--video", "h264", "--gpu", "cpu" },
        null,
    );
    try std.testing.expectEqual(.h264, parsed.config.video);
    try std.testing.expectEqual(.cpu, parsed.config.gpu);
}
