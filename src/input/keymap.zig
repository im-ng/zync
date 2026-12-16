const std = @import("std");

/// Browser physical key names to Linux evdev key codes. Unknown keys return
/// null instead of injecting a wrong key.
pub fn keycode(code: []const u8) ?i32 {
    const table = [_]struct { name: []const u8, value: i32 }{
        .{ .name = "Escape", .value = 1 },
        .{ .name = "Digit1", .value = 2 },
        .{ .name = "Digit2", .value = 3 },
        .{ .name = "Digit3", .value = 4 },
        .{ .name = "Digit4", .value = 5 },
        .{ .name = "Digit5", .value = 6 },
        .{ .name = "Digit6", .value = 7 },
        .{ .name = "Digit7", .value = 8 },
        .{ .name = "Digit8", .value = 9 },
        .{ .name = "Digit9", .value = 10 },
        .{ .name = "Digit0", .value = 11 },
        .{ .name = "Minus", .value = 12 },
        .{ .name = "Equal", .value = 13 },
        .{ .name = "Backspace", .value = 14 },
        .{ .name = "Tab", .value = 15 },
        .{ .name = "KeyQ", .value = 16 },
        .{ .name = "KeyW", .value = 17 },
        .{ .name = "KeyE", .value = 18 },
        .{ .name = "KeyR", .value = 19 },
        .{ .name = "KeyT", .value = 20 },
        .{ .name = "KeyY", .value = 21 },
        .{ .name = "KeyU", .value = 22 },
        .{ .name = "KeyI", .value = 23 },
        .{ .name = "KeyO", .value = 24 },
        .{ .name = "KeyP", .value = 25 },
        .{ .name = "BracketLeft", .value = 26 },
        .{ .name = "BracketRight", .value = 27 },
        .{ .name = "Enter", .value = 28 },
        .{ .name = "ControlLeft", .value = 29 },
        .{ .name = "KeyA", .value = 30 },
        .{ .name = "KeyS", .value = 31 },
        .{ .name = "KeyD", .value = 32 },
        .{ .name = "KeyF", .value = 33 },
        .{ .name = "KeyG", .value = 34 },
        .{ .name = "KeyH", .value = 35 },
        .{ .name = "KeyJ", .value = 36 },
        .{ .name = "KeyK", .value = 37 },
        .{ .name = "KeyL", .value = 38 },
        .{ .name = "Semicolon", .value = 39 },
        .{ .name = "Quote", .value = 40 },
        .{ .name = "Backquote", .value = 41 },
        .{ .name = "ShiftLeft", .value = 42 },
        .{ .name = "Backslash", .value = 43 },
        .{ .name = "KeyZ", .value = 44 },
        .{ .name = "KeyX", .value = 45 },
        .{ .name = "KeyC", .value = 46 },
        .{ .name = "KeyV", .value = 47 },
        .{ .name = "KeyB", .value = 48 },
        .{ .name = "KeyN", .value = 49 },
        .{ .name = "KeyM", .value = 50 },
        .{ .name = "Comma", .value = 51 },
        .{ .name = "Period", .value = 52 },
        .{ .name = "Slash", .value = 53 },
        .{ .name = "ShiftRight", .value = 54 },
        .{ .name = "NumpadMultiply", .value = 55 },
        .{ .name = "AltLeft", .value = 56 },
        .{ .name = "Space", .value = 57 },
        .{ .name = "CapsLock", .value = 58 },
        .{ .name = "F1", .value = 59 },
        .{ .name = "F2", .value = 60 },
        .{ .name = "F3", .value = 61 },
        .{ .name = "F4", .value = 62 },
        .{ .name = "F5", .value = 63 },
        .{ .name = "F6", .value = 64 },
        .{ .name = "F7", .value = 65 },
        .{ .name = "F8", .value = 66 },
        .{ .name = "F9", .value = 67 },
        .{ .name = "F10", .value = 68 },
        .{ .name = "F11", .value = 87 },
        .{ .name = "F12", .value = 88 },
        .{ .name = "AltRight", .value = 100 },
        .{ .name = "ControlRight", .value = 97 },
        .{ .name = "MetaLeft", .value = 125 },
        .{ .name = "MetaRight", .value = 126 },
        .{ .name = "ArrowLeft", .value = 105 },
        .{ .name = "ArrowUp", .value = 103 },
        .{ .name = "ArrowRight", .value = 106 },
        .{ .name = "ArrowDown", .value = 108 },
        .{ .name = "Home", .value = 102 },
        .{ .name = "End", .value = 107 },
        .{ .name = "PageUp", .value = 104 },
        .{ .name = "PageDown", .value = 109 },
        .{ .name = "Delete", .value = 111 },
        .{ .name = "Insert", .value = 110 },
    };
    for (table) |entry| {
        if (std.mem.eql(u8, entry.name, code)) {
            return entry.value;
        }
    }
    return null;
}

test "common keys map to evdev codes" {
    try std.testing.expectEqual(30, keycode("KeyA").?);
    try std.testing.expectEqual(57, keycode("Space").?);
    try std.testing.expectEqual(null, keycode("Unknown"));
}
