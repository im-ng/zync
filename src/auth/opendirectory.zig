const std = @import("std");

/// OpenDirectory verification from the macOS spike. The Objective-C shim owns
/// the CF/Foundation objects and returns 0 for ok, 1 for a rejected
/// credential, and -1 for a lookup or backend failure.
extern fn zync_macos_verify_password(
    user: [*:0]const u8,
    password: [*:0]const u8,
    err: [*]u8,
    errcap: usize,
) c_int;

pub const Result = enum { ok, denied };
pub const Error = error{ EmptyPassword, DeniedStartup } || std.mem.Allocator.Error;

pub fn check(
    allocator: std.mem.Allocator,
    io: std.Io,
    user: []const u8,
    password: []const u8,
) Error!Result {
    _ = io;
    if (password.len == 0) {
        return error.EmptyPassword;
    }
    const user_z = try allocator.dupeSentinel(u8, user, 0);
    defer allocator.free(user_z);
    const password_z = try allocator.dupeSentinel(u8, password, 0);
    defer {
        @memset(@constCast(password_z), 0);
        allocator.free(password_z);
    }
    var error_buffer: [512]u8 = undefined;
    error_buffer[0] = 0;
    return switch (zync_macos_verify_password(
        user_z,
        password_z,
        &error_buffer,
        error_buffer.len,
    )) {
        0 => .ok,
        1 => .denied,
        else => error.DeniedStartup,
    };
}

test "an empty password is refused before OpenDirectory starts" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const result = check(arena.allocator(), std.testing.io, "anu", "");
    try std.testing.expectError(error.EmptyPassword, result);
}
