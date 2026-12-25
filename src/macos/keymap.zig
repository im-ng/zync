const std = @import("std");

/// Modifier bits accepted by zync_macos_key_event. They mirror CGEventFlags
/// without exposing CoreGraphics types to Zig callers.
pub const Modifier = struct {
    pub const shift: u32 = 1;
    pub const control: u32 = 2;
    pub const option: u32 = 4;
    pub const command: u32 = 8;
};

/// W3C KeyboardEvent.code to macOS virtual key code (Carbon kVK_* values).
/// Returns null for unmapped keys instead of guessing a physical key.
pub fn keycode(code: []const u8) ?u16 {
    const table = [_]struct { name: []const u8, value: u16 }{
        .{ .name = "KeyA", .value = 0x00 },
        .{ .name = "KeyS", .value = 0x01 },
        .{ .name = "KeyD", .value = 0x02 },
        .{ .name = "KeyF", .value = 0x03 },
        .{ .name = "KeyH", .value = 0x04 },
        .{ .name = "KeyG", .value = 0x05 },
        .{ .name = "KeyZ", .value = 0x06 },
        .{ .name = "KeyX", .value = 0x07 },
        .{ .name = "KeyC", .value = 0x08 },
        .{ .name = "KeyV", .value = 0x09 },
        .{ .name = "KeyB", .value = 0x0B },
        .{ .name = "KeyQ", .value = 0x0C },
        .{ .name = "KeyW", .value = 0x0D },
        .{ .name = "KeyE", .value = 0x0E },
        .{ .name = "KeyR", .value = 0x0F },
        .{ .name = "KeyY", .value = 0x10 },
        .{ .name = "KeyT", .value = 0x11 },
        .{ .name = "KeyO", .value = 0x1F },
        .{ .name = "KeyU", .value = 0x20 },
        .{ .name = "KeyI", .value = 0x22 },
        .{ .name = "KeyP", .value = 0x23 },
        .{ .name = "KeyL", .value = 0x25 },
        .{ .name = "KeyJ", .value = 0x26 },
        .{ .name = "KeyK", .value = 0x28 },
        .{ .name = "KeyN", .value = 0x2D },
        .{ .name = "KeyM", .value = 0x2E },
        .{ .name = "Digit1", .value = 0x12 },
        .{ .name = "Digit2", .value = 0x13 },
        .{ .name = "Digit3", .value = 0x14 },
        .{ .name = "Digit4", .value = 0x15 },
        .{ .name = "Digit6", .value = 0x16 },
        .{ .name = "Digit5", .value = 0x17 },
        .{ .name = "Digit9", .value = 0x19 },
        .{ .name = "Digit7", .value = 0x1A },
        .{ .name = "Digit8", .value = 0x1C },
        .{ .name = "Digit0", .value = 0x1D },
        .{ .name = "Minus", .value = 0x1B },
        .{ .name = "Equal", .value = 0x18 },
        .{ .name = "BracketLeft", .value = 0x21 },
        .{ .name = "BracketRight", .value = 0x1E },
        .{ .name = "Backslash", .value = 0x2A },
        .{ .name = "Semicolon", .value = 0x29 },
        .{ .name = "Quote", .value = 0x27 },
        .{ .name = "Backquote", .value = 0x32 },
        .{ .name = "Comma", .value = 0x2B },
        .{ .name = "Period", .value = 0x2F },
        .{ .name = "Slash", .value = 0x2C },
        .{ .name = "Enter", .value = 0x24 },
        .{ .name = "Tab", .value = 0x30 },
        .{ .name = "Space", .value = 0x31 },
        .{ .name = "Backspace", .value = 0x33 },
        .{ .name = "Escape", .value = 0x35 },
        .{ .name = "Delete", .value = 0x75 },
        .{ .name = "CapsLock", .value = 0x39 },
        .{ .name = "ShiftLeft", .value = 0x38 },
        .{ .name = "ShiftRight", .value = 0x3C },
        .{ .name = "AltLeft", .value = 0x3A },
        .{ .name = "AltRight", .value = 0x3D },
        .{ .name = "ControlLeft", .value = 0x3B },
        .{ .name = "ControlRight", .value = 0x3E },
        .{ .name = "MetaLeft", .value = 0x37 },
        .{ .name = "MetaRight", .value = 0x36 },
        .{ .name = "ArrowLeft", .value = 0x7B },
        .{ .name = "ArrowRight", .value = 0x7C },
        .{ .name = "ArrowDown", .value = 0x7D },
        .{ .name = "ArrowUp", .value = 0x7E },
        .{ .name = "Home", .value = 0x73 },
        .{ .name = "End", .value = 0x77 },
        .{ .name = "PageUp", .value = 0x74 },
        .{ .name = "PageDown", .value = 0x79 },
        .{ .name = "F1", .value = 0x7A },
        .{ .name = "F2", .value = 0x78 },
        .{ .name = "F3", .value = 0x63 },
        .{ .name = "F4", .value = 0x76 },
        .{ .name = "F5", .value = 0x60 },
        .{ .name = "F6", .value = 0x61 },
        .{ .name = "F7", .value = 0x62 },
        .{ .name = "F8", .value = 0x64 },
        .{ .name = "F9", .value = 0x65 },
        .{ .name = "F10", .value = 0x6D },
        .{ .name = "F11", .value = 0x67 },
        .{ .name = "F12", .value = 0x6F },
        .{ .name = "F13", .value = 0x69 },
        .{ .name = "F14", .value = 0x6B },
        .{ .name = "F15", .value = 0x71 },
        .{ .name = "F16", .value = 0x6A },
        .{ .name = "F17", .value = 0x40 },
        .{ .name = "F18", .value = 0x4F },
        .{ .name = "F19", .value = 0x50 },
        .{ .name = "F20", .value = 0x5A },
        .{ .name = "Numpad0", .value = 0x52 },
        .{ .name = "Numpad1", .value = 0x53 },
        .{ .name = "Numpad2", .value = 0x54 },
        .{ .name = "Numpad3", .value = 0x55 },
        .{ .name = "Numpad4", .value = 0x56 },
        .{ .name = "Numpad5", .value = 0x57 },
        .{ .name = "Numpad6", .value = 0x58 },
        .{ .name = "Numpad7", .value = 0x59 },
        .{ .name = "Numpad8", .value = 0x5B },
        .{ .name = "Numpad9", .value = 0x5C },
        .{ .name = "NumpadDecimal", .value = 0x41 },
        .{ .name = "NumpadMultiply", .value = 0x43 },
        .{ .name = "NumpadAdd", .value = 0x45 },
        .{ .name = "NumpadDivide", .value = 0x4B },
        .{ .name = "NumpadEnter", .value = 0x4C },
        .{ .name = "NumpadSubtract", .value = 0x4E },
    };
    for (table) |entry| {
        if (std.mem.eql(u8, entry.name, code)) {
            return entry.value;
        }
    }
    return null;
}

test "macOS keycodes match Carbon virtual keys" {
    try std.testing.expectEqual(@as(u16, 0x00), keycode("KeyA").?);
    try std.testing.expectEqual(@as(u16, 0x24), keycode("Enter").?);
    try std.testing.expectEqual(@as(u16, 0x37), keycode("MetaLeft").?);
    try std.testing.expectEqual(@as(?u16, null), keycode("Unknown"));
}

/// Modifier bit for a macOS virtual key code, or null for non-modifier keys.
pub fn modifierMask(key_code: u16) ?u32 {
    return switch (key_code) {
        0x38, 0x3C => Modifier.shift,
        0x3B, 0x3E => Modifier.control,
        0x3A, 0x3D => Modifier.option,
        0x37, 0x36 => Modifier.command,
        else => null,
    };
}

test "modifier masks are additive" {
    const mask = Modifier.shift | Modifier.command;
    try std.testing.expectEqual(@as(u32, 9), mask);
    try std.testing.expectEqual(@as(?u32, Modifier.command), modifierMask(0x37));
    try std.testing.expectEqual(@as(?u32, null), modifierMask(0x00));
}
