const std = @import("std");
const macos = @import("macos.zig");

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
    _ = env;
    const screen = macos.screenCapturePreflight();
    const accessibility = macos.accessibilityTrusted(false);
    check(
        io,
        screen,
        "screen recording",
        if (screen) "granted" else "not granted; enable in System Settings",
    );
    check(
        io,
        accessibility,
        "accessibility",
        if (accessibility) "granted" else "not granted; input injection needs it",
    );
    const display = macos.displayInfo();
    var display_text: [128]u8 = undefined;
    const display_line = std.fmt.bufPrint(
        &display_text,
        "{d}x{d} px, {d:.1}x{d:.1} pt",
        .{ display.width_px, display.height_px, display.width_pts, display.height_pts },
    ) catch "unknown";
    check(io, display.width_px > 0 and display.height_px > 0, "display", display_line);

    const cert = std.fs.path.join(allocator, &.{ home, ".config/zync/zync.pem" }) catch "";
    const key = std.fs.path.join(allocator, &.{ home, ".config/zync/zync-key.pem" }) catch "";
    const dir = std.Io.Dir.cwd();
    const cert_ok = if (dir.access(io, cert, .{})) |_| true else |_| false;
    const key_ok = if (dir.access(io, key, .{})) |_| true else |_| false;
    check(io, cert_ok and key_ok, "certificate", cert);
}
