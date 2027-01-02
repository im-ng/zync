//! Internal root for the zync executable. It groups the shared types used by
//! `main.zig` and by tests. It is not exposed as an importable `zync` module.
pub const Config = @import("config.zig").Config;
pub const cli = @import("cli.zig");
pub const diag = @import("diag.zig");
pub const dbus_codec = @import("desktop/dbus_codec.zig");
pub const dbus = @import("desktop/dbus.zig");
pub const portal = @import("desktop/portal.zig");
pub const tray = @import("desktop/tray.zig");
pub const session = @import("auth/session.zig");
pub const test_picture = @import("video/test_picture.zig");
pub const ws = @import("net/ws.zig");
pub const http = @import("net/http.zig");
pub const tls = @import("net/tls.zig");
pub const net_timeout = @import("net/timeout.zig");
pub const vframe = @import("video/frame.zig");
pub const vconvert = @import("video/convert.zig");
pub const vx264 = @import("video/x264.zig");
pub const vvp9 = @import("video/vp9.zig");
pub const vvp8 = @import("video/vp8.zig");
pub const vopenh264 = @import("video/openh264.zig");
pub const vencoder = @import("video/encoder.zig");
pub const keymap = @import("input/keymap.zig");
pub const inject = @import("input/inject.zig");
pub const doctor = @import("doctor.zig");
pub const live_raw = @import("video/live_raw.zig");
pub const hub_control = @import("hub/control.zig");
pub const credential = @import("auth/credential.zig");
pub const clipboard = @import("clipboard.zig");

test {
    const builtin = @import("builtin");
    _ = cli;
    _ = diag;
    _ = session;
    _ = test_picture;
    _ = ws;
    _ = http;
    _ = tls;
    _ = net_timeout;
    _ = vframe;
    _ = vconvert;
    _ = vx264;
    _ = vvp9;
    _ = vvp8;
    _ = vopenh264;
    _ = vencoder;
    _ = keymap;
    _ = inject;
    _ = live_raw;
    _ = hub_control;
    _ = credential;
    _ = clipboard;
    if (builtin.os.tag == .linux) {
        _ = dbus_codec;
        _ = dbus;
        _ = portal;
        _ = tray;
        _ = doctor;
        _ = @import("auth/pam.zig");
    } else {
        _ = @import("auth/opendirectory.zig");
        _ = @import("macos/backend.zig");
        _ = @import("macos/app.zig");
    }
}
