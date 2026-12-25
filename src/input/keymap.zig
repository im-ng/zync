const std = @import("std");
const builtin = @import("builtin");

const impl = if (builtin.os.tag == .macos)
    @import("../macos/keymap.zig")
else
    @import("keymap_evdev.zig");

/// Browser physical key name to the platform key code: Linux evdev codes or
/// macOS Carbon virtual key codes. Unknown keys return null.
pub fn keycode(code: []const u8) ?i32 {
    if (comptime builtin.os.tag == .macos) {
        const value: ?u16 = impl.keycode(code);
        return if (value) |key| @intCast(key) else null;
    } else {
        return impl.keycode(code);
    }
}

test {
    _ = impl;
}
