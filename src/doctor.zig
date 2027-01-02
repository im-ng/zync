const std = @import("std");
const dbus = @import("desktop/dbus.zig");

pub const systemd_unit =
    \\[Unit]
    \\Description=Zync desktop sharing
    \\After=graphical-session.target
    \\PartOf=graphical-session.target
    \\
    \\[Service]
    \\Type=simple
    \\ExecStart=%h/.local/bin/zync
    \\Restart=on-failure
    \\RestartSec=2
    \\
    \\[Install]
    \\WantedBy=graphical-session.target
    \\
;

fn check(io: std.Io, ok: bool, label: []const u8, detail: []const u8) void {
    const out = std.Io.File.stdout();
    const mark: []const u8 = if (ok) "ok  " else "FAIL";
    var line: [512]u8 = undefined;
    const text = std.fmt.bufPrint(&line, "{s} {s}: {s}\n", .{ mark, label, detail }) catch return;
    out.writeStreamingAll(io, text) catch return;
}

pub fn run(
    allocator: std.mem.Allocator,
    io: std.Io,
    env: ?*const std.process.Environ.Map,
    home: []const u8,
) void {
    const get = struct {
        fn value(map: ?*const std.process.Environ.Map, key: []const u8) []const u8 {
            if (map) |m| {
                return m.get(key) orelse "";
            }
            return "";
        }
    }.value;

    const session_type = get(env, "XDG_SESSION_TYPE");
    check(io, std.mem.eql(u8, session_type, "wayland"), "session type", session_type);
    const address = get(env, "DBUS_SESSION_BUS_ADDRESS");
    check(io, address.len > 0, "session bus", address);

    var uid_buf: [32]u8 = undefined;
    const uid = std.fmt.bufPrint(&uid_buf, "{d}", .{std.c.getuid()}) catch "0";
    const runtime = std.fmt.allocPrint(allocator, "/run/user/{s}", .{uid}) catch "";
    const pipewire = std.fmt.allocPrint(allocator, "{s}/pipewire-0", .{runtime}) catch "";
    const dir = std.Io.Dir.cwd();
    const pipewire_ok = if (dir.access(io, pipewire, .{})) |_| true else |_| false;
    check(io, pipewire_ok, "PipeWire", pipewire);

    var version_ok = false;
    var version_buffer: [32]u8 = undefined;
    var version_text: []const u8 = "unavailable";
    if (address.len > 0) {
        if (dbus.Connection.connect(allocator, io, address)) |bus_value| {
            var bus = bus_value;
            defer bus.deinit();
            const reply = bus.call(.{
                .destination = "org.freedesktop.portal.Desktop",
                .path = "/org/freedesktop/portal/desktop",
                .interface = "org.freedesktop.DBus.Properties",
                .member = "Get",
                .body_signature = "ss",
                .body = &.{
                    .{ .string = "org.freedesktop.portal.ScreenCast" },
                    .{ .string = "version" },
                },
            }) catch null;
            if (reply) |message| {
                if (message.body.len == 1 and message.body[0] == .variant and
                    message.body[0].variant.value.* == .uint32)
                {
                    version_ok = true;
                    const number = message.body[0].variant.value.uint32;
                    version_text = std.fmt.bufPrint(
                        &version_buffer,
                        "{d}",
                        .{number},
                    ) catch version_text;
                }
            }
        } else |_| {}
    }
    check(io, version_ok, "portal version", version_text);

    const cert = std.fs.path.join(allocator, &.{ home, ".config/zync/zync.pem" }) catch "";
    const key = std.fs.path.join(allocator, &.{ home, ".config/zync/zync-key.pem" }) catch "";
    const cert_ok = if (dir.access(io, cert, .{})) |_| true else |_| false;
    const key_ok = if (dir.access(io, key, .{})) |_| true else |_| false;
    check(io, cert_ok and key_ok, "certificate", cert);

    const wl_paste = executableInPath(allocator, io, env, "wl-paste");
    const wl_copy = executableInPath(allocator, io, env, "wl-copy");
    check(
        io,
        wl_paste and wl_copy,
        "clipboard",
        if (wl_paste and wl_copy)
            "wl-paste and wl-copy available"
        else if (!wl_paste and !wl_copy)
            "missing wl-clipboard (install wl-clipboard)"
        else if (!wl_paste)
            "wl-paste missing (install wl-clipboard)"
        else
            "wl-copy missing (install wl-clipboard)",
    );
}

fn executableInPath(
    allocator: std.mem.Allocator,
    io: std.Io,
    env: ?*const std.process.Environ.Map,
    name: []const u8,
) bool {
    const path_env = if (env) |map| map.get("PATH") orelse "" else "";
    if (path_env.len == 0) return false;
    var dirs = std.mem.splitScalar(u8, path_env, ':');
    while (dirs.next()) |dir| {
        if (dir.len == 0) continue;
        const candidate = std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir, name }) catch return false;
        defer allocator.free(candidate);
        std.Io.Dir.accessAbsolute(io, candidate, .{}) catch continue;
        return true;
    }
    return false;
}
