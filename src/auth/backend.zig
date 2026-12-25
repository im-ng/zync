//! Platform-selected password verification. Linux keeps PAM's cockpit
//! service; macOS uses OpenDirectory for local accounts. Both implementations
//! expose the same signature so the HTTP login path stays shared.
const std = @import("std");
const builtin = @import("builtin");

const impl = if (builtin.os.tag == .macos)
    @import("opendirectory.zig")
else
    @import("pam.zig");

pub const Result = impl.Result;
pub const Error = impl.Error;

pub fn check(
    allocator: std.mem.Allocator,
    io: std.Io,
    user: []const u8,
    password: []const u8,
) Error!Result {
    return impl.check(allocator, io, user, password);
}
