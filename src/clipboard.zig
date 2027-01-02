const std = @import("std");
const builtin = @import("builtin");
const timeout = @import("net/timeout.zig");

/// Hard cap for clipboard payloads. The browser client also enforces this so a
/// paste cannot overflow the WebSocket text buffer.
pub const max_text_bytes: usize = 32 * 1024;

pub const Error = error{
    Unavailable,
    TooLarge,
    ClipboardFailed,
    OutOfMemory,
};

const is_macos = builtin.os.tag == .macos;

extern fn zync_macos_clipboard_read(
    out: *?[*]u8,
    length: *usize,
    max_bytes: usize,
    err: [*]u8,
    errcap: usize,
) c_int;
extern fn zync_macos_clipboard_write(
    data: [*]const u8,
    length: usize,
    err: [*]u8,
    errcap: usize,
) c_int;
extern fn zync_macos_free(ptr: ?*anyopaque) void;

/// Read UTF-8 text from the desktop clipboard. Returns `null` when there is no
/// text (or no selection) so the caller can present a friendly empty state.
pub fn read(allocator: std.mem.Allocator, io: std.Io) Error!?[]u8 {
    const text = if (comptime is_macos)
        try readMacos(allocator)
    else
        try readLinux(allocator, io);
    const value = text orelse return null;
    if (value.len > max_text_bytes) {
        allocator.free(value);
        return error.TooLarge;
    }
    if (!std.unicode.utf8ValidateSlice(value)) {
        allocator.free(value);
        return error.ClipboardFailed;
    }
    return value;
}

/// Replace the desktop clipboard with UTF-8 text.
pub fn write(io: std.Io, text: []const u8) Error!void {
    try validateText(text);
    if (comptime is_macos) {
        try writeMacos(text);
    } else {
        try writeLinux(io, text);
    }
}

pub fn validateText(text: []const u8) Error!void {
    if (text.len > max_text_bytes) {
        return error.TooLarge;
    }
    if (!std.unicode.utf8ValidateSlice(text)) {
        return error.ClipboardFailed;
    }
}

fn readMacos(allocator: std.mem.Allocator) Error!?[]u8 {
    var out: ?[*]u8 = null;
    var length: usize = 0;
    var err_buffer: [256]u8 = undefined;
    err_buffer[0] = 0;
    const rc = zync_macos_clipboard_read(
        &out,
        &length,
        max_text_bytes,
        &err_buffer,
        err_buffer.len,
    );
    if (rc == 2) return error.TooLarge;
    if (rc != 0) {
        if (out) |pointer| zync_macos_free(@ptrCast(pointer));
        return error.ClipboardFailed;
    }
    const pointer = out orelse return null;
    defer zync_macos_free(@ptrCast(pointer));
    if (length > max_text_bytes) return error.TooLarge;
    const copy = allocator.dupe(u8, pointer[0..length]) catch return error.OutOfMemory;
    return copy;
}

fn writeMacos(text: []const u8) Error!void {
    var err_buffer: [256]u8 = undefined;
    err_buffer[0] = 0;
    const rc = zync_macos_clipboard_write(
        text.ptr,
        text.len,
        &err_buffer,
        err_buffer.len,
    );
    if (rc != 0) return error.ClipboardFailed;
}

const wl_paste_types = [_][]const u8{
    "text/plain;charset=utf-8",
    "text/plain",
    "UTF8_STRING",
};

fn readLinux(allocator: std.mem.Allocator, io: std.Io) Error!?[]u8 {
    // GNOME Wayland has no clipboard portal for background services. wl-paste
    // works where the session provides text data-control/Wayland selection;
    // try the common text MIME spellings before treating the clipboard as
    // non-text.
    for (wl_paste_types) |mime| {
        const result = std.process.run(allocator, io, .{
            .argv = &.{ "wl-paste", "--no-newline", "--type", mime },
            .stdout_limit = .limited(max_text_bytes),
            .stderr_limit = .limited(1024),
            .timeout = timeout.durationTimeout(std.Io.Duration.fromMilliseconds(750)),
        }) catch |err| {
            std.debug.print("zync: Linux clipboard requires wl-clipboard (wl-paste): {s}\n", .{@errorName(err)});
            if (err == error.OutOfMemory) return error.OutOfMemory;
            if (err == error.StreamTooLong) return error.TooLarge;
            if (err == error.FileNotFound) return error.Unavailable;
            return error.Unavailable;
        };
        if (!result.term.success()) {
            allocator.free(result.stdout);
            allocator.free(result.stderr);
            continue;
        }
        allocator.free(result.stderr);
        if (result.stdout.len > max_text_bytes) {
            allocator.free(result.stdout);
            return error.TooLarge;
        }
        if (!std.unicode.utf8ValidateSlice(result.stdout)) {
            allocator.free(result.stdout);
            return error.ClipboardFailed;
        }
        return result.stdout;
    }
    return null;
}

fn writeLinux(io: std.Io, text: []const u8) Error!void {
    var child = std.process.spawn(io, .{
        .argv = &.{"wl-copy"},
        .stdin = .pipe,
        .stdout = .ignore,
        .stderr = .ignore,
    }) catch |err| {
        std.debug.print("zync: Linux clipboard requires wl-clipboard (wl-copy): {s}\n", .{@errorName(err)});
        if (err == error.OutOfMemory) return error.OutOfMemory;
        return error.Unavailable;
    };
    if (child.stdin) |stdin| {
        stdin.writeStreamingAll(io, text) catch {
            stdin.close(io);
            child.stdin = null;
            child.kill(io);
            return error.ClipboardFailed;
        };
        stdin.close(io);
        child.stdin = null;
    } else {
        child.kill(io);
        return error.ClipboardFailed;
    }
    const term = child.wait(io) catch return error.ClipboardFailed;
    if (!term.success()) return error.ClipboardFailed;
}

test "clipboard text validation rejects oversize and invalid UTF-8" {
    try validateText("hello\nworld");
    try std.testing.expectError(error.ClipboardFailed, validateText(&[_]u8{0xff}));
    var oversized: [max_text_bytes + 1]u8 = undefined;
    @memset(&oversized, 'a');
    try std.testing.expectError(error.TooLarge, validateText(&oversized));
}
