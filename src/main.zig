//! The zync executable. Stage 0 delivered the CLI shape; stage 1 wires the
//! two diagnostic commands that prove the portal and PAM work on the desktop.
const std = @import("std");
const builtin = @import("builtin");
const cli = @import("root.zig").cli;
const linux = builtin.os.tag == .linux;

pub fn main(init: std.process.Init) !void {
    var arena = std.heap.ArenaAllocator.init(init.gpa);
    defer arena.deinit();
    const allocator = arena.allocator();

    var args = std.ArrayList([]const u8).empty;
    defer args.deinit(allocator);
    var it = std.process.Args.Iterator.init(init.minimal.args);
    while (it.next()) |arg| {
        try args.append(allocator, arg);
    }

    const parsed = cli.parse(allocator, args.items, init.environ_map) catch |err| {
        std.debug.print("zync: {s}\n", .{@errorName(err)});
        std.process.exit(2);
    };

    switch (parsed.command) {
        .help => try std.Io.File.stdout().writeStreamingAll(init.io, cli.help_text),
        .version => try std.Io.File.stdout().writeStreamingAll(init.io, "zync 0.2.0\n"),
        .run => {
            // Plain HTTP is still limited to loopback by config.validate().
            // The default path now uses HTTPS with the mkcert certificate.
            const server = @import("net/server.zig");
            const home = envValue(init.environ_map, "HOME") orelse return error.MissingHome;
            const user = try currentUser(allocator, init.io, init.environ_map);
            const dbus_address = envValue(init.environ_map, "DBUS_SESSION_BUS_ADDRESS");
            if (comptime builtin.os.tag == .macos) {
                const tray = @import("macos/tray.zig");
                const use_tray = tray.isBundleLaunch(args.items, init.environ_map);
                if (use_tray) {
                    const mac_app = @import("macos/app.zig");
                    mac_app.run(
                        init.gpa,
                        allocator,
                        init.io,
                        parsed.config,
                        user,
                        home,
                        dbus_address,
                    ) catch |err| {
                        std.debug.print("zync: startup failed: {s}\n", .{@errorName(err)});
                        std.process.exit(1);
                    };
                } else {
                    server.run(init.gpa, init.io, parsed.config, user, home, dbus_address) catch |err| {
                        std.debug.print("zync: startup failed: {s}\n", .{@errorName(err)});
                        std.process.exit(1);
                    };
                }
            } else {
                server.run(init.gpa, init.io, parsed.config, user, home, dbus_address) catch |err| {
                    std.debug.print("zync: startup failed: {s}\n", .{@errorName(err)});
                    std.process.exit(1);
                };
            }
        },
        .probe => {
            if (linux) {
                try probe(allocator, init.io, init.environ_map, parsed.probe_out);
            } else {
                try notYet(init.io, "probe (Linux only)", 1);
            }
        },
        .auth_check => {
            try authCheck(allocator, init.io, init.environ_map);
        },
        .doctor => {
            const home = envValue(init.environ_map, "HOME") orelse "";
            if (linux) {
                const doctor = @import("doctor.zig");
                doctor.run(allocator, init.io, init.environ_map, home);
            } else {
                const doctor = @import("macos/doctor.zig");
                doctor.run(allocator, init.io, init.environ_map, home);
            }
        },
        .systemd_unit => {
            if (linux) {
                try std.Io.File.stdout().writeStreamingAll(
                    init.io,
                    @import("doctor.zig").systemd_unit,
                );
            } else {
                try notYet(init.io, "systemd-unit (Linux only)", 1);
            }
        },
        .prelogin_greeter, .prelogin_user => {
            if (linux) {
                const prelogin = @import("prelogin/run.zig");
                const home = envValue(init.environ_map, "HOME") orelse "";
                const user = try currentUser(allocator, init.io, init.environ_map);
                const dbus_address = envValue(init.environ_map, "DBUS_SESSION_BUS_ADDRESS");
                const result = if (parsed.command == .prelogin_greeter)
                    prelogin.runGreeter(
                        allocator,
                        init.gpa,
                        init.io,
                        init.environ_map,
                        user,
                        home,
                        dbus_address,
                    )
                else
                    prelogin.runUser(
                        allocator,
                        init.gpa,
                        init.io,
                        init.environ_map,
                        user,
                        home,
                        dbus_address,
                    );
                result catch |err| {
                    std.debug.print("zync: pre-login server failed: {s}\n", .{@errorName(err)});
                    std.process.exit(1);
                };
            } else {
                try notYet(init.io, "pre-login (Linux only)", 1);
            }
        },
        .credential_hash => {
            const credential = @import("auth/credential.zig");
            var buffer: [4096]u8 = undefined;
            const count = try std.Io.File.stdin().readStreaming(init.io, &.{&buffer});
            const password = std.mem.trimEnd(u8, buffer[0..count], "\r\n");
            const encoded = credential.hash(init.io, allocator, password) catch |err| {
                @memset(buffer[0..count], 0);
                std.debug.print("zync: credential hash failed: {s}\n", .{@errorName(err)});
                std.process.exit(2);
            };
            @memset(buffer[0..count], 0);
            try std.Io.File.stdout().writeStreamingAll(init.io, encoded);
            try std.Io.File.stdout().writeStreamingAll(init.io, "\n");
        },
    }
}

fn notYet(io: std.Io, name: []const u8, stage: u8) !void {
    const out = std.Io.File.stdout();
    try out.writeStreamingAll(io, "zync: ");
    try out.writeStreamingAll(io, name);
    try out.writeStreamingAll(io, " is not wired yet (stage ");
    var digits: [3]u8 = undefined;
    const number = try std.fmt.bufPrint(&digits, "{d}", .{stage});
    try out.writeStreamingAll(io, number);
    try out.writeStreamingAll(io, " of plan.md)\n");
    std.process.exit(2);
}

fn envValue(environ: ?*const std.process.Environ.Map, key: []const u8) ?[]const u8 {
    if (environ) |map| {
        return map.get(key);
    }
    return null;
}

fn currentUser(
    allocator: std.mem.Allocator,
    io: std.Io,
    environ: ?*const std.process.Environ.Map,
) ![]const u8 {
    if (envValue(environ, "USER")) |name| {
        if (name.len > 0) {
            return allocator.dupe(u8, name);
        }
    }
    if (envValue(environ, "LOGNAME")) |name| {
        if (name.len > 0) {
            return allocator.dupe(u8, name);
        }
    }
    const contents = try std.Io.Dir.cwd().readFileAlloc(
        io,
        "/etc/passwd",
        allocator,
        .limited(1 << 20),
    );
    var lines = std.mem.splitScalar(u8, contents, '\n');
    const wanted = std.c.getuid();
    while (lines.next()) |line| {
        var fields = std.mem.splitScalar(u8, line, ':');
        const name = fields.next() orelse continue;
        _ = fields.next() orelse continue;
        const uid_text = fields.next() orelse continue;
        const uid = std.fmt.parseInt(u32, uid_text, 10) catch continue;
        if (uid == wanted) {
            return allocator.dupe(u8, name);
        }
    }
    return error.NoUser;
}

fn authCheck(
    allocator: std.mem.Allocator,
    io: std.Io,
    environ: ?*const std.process.Environ.Map,
) !void {
    const auth = @import("auth/backend.zig");
    var buffer: [4096]u8 = undefined;
    const count = try std.Io.File.stdin().readStreaming(io, &.{&buffer});
    const password = std.mem.trimEnd(u8, buffer[0..count], "\r\n");

    const user = try currentUser(allocator, io, environ);
    const result = auth.check(allocator, io, user, password) catch |err| switch (err) {
        error.EmptyPassword => {
            @memset(buffer[0..count], 0);
            try std.Io.File.stdout().writeStreamingAll(io, "empty password\n");
            std.process.exit(2);
        },
        else => return err,
    };
    // PAM copies the password into its own conversation response; clear ours.
    @memset(buffer[0..count], 0);

    const out = std.Io.File.stdout();
    switch (result) {
        .ok => try out.writeStreamingAll(io, "ok\n"),
        .denied => {
            // A wrong answer takes long enough that guessing is expensive.
            try std.Io.sleep(io, std.Io.Duration.fromMilliseconds(600), .awake);
            try out.writeStreamingAll(io, "denied\n");
            std.process.exit(1);
        },
    }
}

const ProbeState = struct {
    allocator: std.mem.Allocator,
    ready: std.atomic.Value(bool) = .init(false),
    pixels: ?[]u8 = null,
    stride: u32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    format: u32 = 0,
    pts_ns: i64 = 0,

    fn onFrame(user: *anyopaque, frame: @import("desktop/pipewire.zig").Frame) void {
        const self: *ProbeState = @ptrCast(@alignCast(user));
        if (self.ready.load(.acquire)) {
            return;
        }
        const copy = std.heap.c_allocator.alloc(u8, frame.pixels.len) catch return;
        @memcpy(copy, frame.pixels);
        self.pixels = copy;
        self.stride = frame.stride;
        self.width = frame.width;
        self.height = frame.height;
        self.format = frame.format;
        self.pts_ns = frame.pts_ns;
        self.ready.store(true, .release);
    }
};

fn probe(
    allocator: std.mem.Allocator,
    io: std.Io,
    environ: ?*const std.process.Environ.Map,
    out_path: ?[]const u8,
) !void {
    const dbus = @import("desktop/dbus.zig");
    const portal_mod = @import("desktop/portal.zig");
    const pw = @import("desktop/pipewire.zig");

    const address = envValue(environ, "DBUS_SESSION_BUS_ADDRESS");
    const home = envValue(environ, "HOME") orelse return error.MissingHome;
    var connection = try dbus.Connection.connect(allocator, io, address);
    defer connection.deinit();
    var portal = try portal_mod.Portal.init(allocator, io, &connection, home);
    defer portal.deinit();

    const out = std.Io.File.stdout();
    var line: [256]u8 = undefined;
    try out.writeStreamingAll(io, try std.fmt.bufPrint(
        &line,
        "portal RemoteDesktop version {d}, ScreenCast version {d}\n",
        .{ portal.remote_version, portal.screencast_version },
    ));
    try out.writeStreamingAll(io, "cursor modes (ScreenCast): 7\n");

    try out.writeStreamingAll(io, "waiting for the GNOME permission dialog...\n");
    try portal.startSession();
    try out.writeStreamingAll(io, try std.fmt.bufPrint(&line, "restore token used: {s}\n", .{
        if (portal.used_restore_token) "yes" else "no",
    }));
    for (portal.streams, 0..) |stream, index| {
        try out.writeStreamingAll(io, try std.fmt.bufPrint(
            &line,
            "stream {d}: node {d}, {d}x{d}, serial {?}\n",
            .{ index, stream.node_id, stream.width, stream.height, stream.pipewire_serial },
        ));
    }
    const fd = try portal.openPipeWireRemote();

    var state = ProbeState{ .allocator = allocator };
    var capture = pw.Capture{};
    const stream = if (portal.streams.len > 0) portal.streams[0] else return error.MissingStream;
    try pw.Capture.start(fd, null, stream.node_id, stream.width, stream.height, 60, .{
        .user = &state,
        .on_frame = ProbeState.onFrame,
    }, &capture);
    defer capture.stop();

    var ticks: usize = 0;
    while (ticks < 2000 and !state.ready.load(.acquire)) : (ticks += 1) {
        try std.Io.sleep(io, std.Io.Duration.fromMilliseconds(10), .awake);
    }
    if (!state.ready.load(.acquire)) {
        try out.writeStreamingAll(io, "zync: no frame arrived; PipeWire state: ");
        try out.writeStreamingAll(io, capture.state);
        try out.writeStreamingAll(io, " error: ");
        try out.writeStreamingAll(io, capture.errorText());
        try out.writeStreamingAll(io, "\n");
        std.process.exit(1);
    }
    defer {
        if (state.pixels) |pixels| {
            std.heap.c_allocator.free(pixels);
        }
    }

    const path = out_path orelse "/tmp/zync-probe.ppm";
    try writePpm(allocator, io, path, &state);
    try out.writeStreamingAll(io, try std.fmt.bufPrint(
        &line,
        "wrote {s} ({d}x{d}, format {d}, pts {d} ns)\n",
        .{ path, state.width, state.height, state.format, state.pts_ns },
    ));
}

fn writePpm(allocator: std.mem.Allocator, io: std.Io, path: []const u8, state: *ProbeState) !void {
    // The probe writes plain RGB so it can be opened by any image viewer.
    // Only the 32-bit formats GNOME negotiates are handled here.
    if (state.format != 8 and state.format != 12) {
        return error.UnsupportedPixelFormat;
    }
    const width: usize = state.width;
    const height: usize = state.height;
    const stride: usize = state.stride;
    const pixels = state.pixels.?;
    var rgb = try allocator.alloc(u8, width * height * 3);
    defer allocator.free(rgb);
    for (0..height) |y| {
        const row = pixels[y * stride ..][0 .. width * 4];
        for (0..width) |x| {
            rgb[(y * width + x) * 3 + 0] = row[x * 4 + 2];
            rgb[(y * width + x) * 3 + 1] = row[x * 4 + 1];
            rgb[(y * width + x) * 3 + 2] = row[x * 4 + 0];
        }
    }

    const file = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    var buffer: [128]u8 = undefined;
    const header = try std.fmt.bufPrint(&buffer, "P6\n{d} {d}\n255\n", .{ width, height });
    try std.Io.File.writeStreamingAll(file, io, header);
    try std.Io.File.writeStreamingAll(file, io, rgb);
}
