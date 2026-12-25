const std = @import("std");

/// The small part of the PAM C API that a password check needs. Declaring it
/// here avoids a dependency on PAM headers; the ABI is stable and the service
/// name is fixed to Cockpit's, which already exists on GNOME desktops.
const PamMessage = extern struct {
    msg_style: c_int,
    msg: ?[*:0]const u8,
};

const PamResponse = extern struct {
    resp: ?[*:0]u8,
    resp_retcode: c_int,
};

const Conversation = extern struct {
    conv: *const fn (
        c_int,
        [*]const *const PamMessage,
        *?*PamResponse,
        ?*anyopaque,
    ) callconv(.c) c_int,
    appdata_ptr: ?*anyopaque,
};

extern fn pam_start(
    service_name: [*:0]const u8,
    user: ?[*:0]const u8,
    conversation: *const Conversation,
    pamh: *?*anyopaque,
) c_int;
extern fn pam_authenticate(pamh: *anyopaque, flags: c_int) c_int;
extern fn pam_acct_mgmt(pamh: *anyopaque, flags: c_int) c_int;
extern fn pam_end(pamh: *anyopaque, status: c_int) c_int;

const success: c_int = 0;
const conversation_error: c_int = 1;
const prompt_echo_off: c_int = 1;
const service_name: [*:0]const u8 = "cockpit";

pub const Result = enum { ok, denied };

pub const Error = error{ EmptyPassword, DeniedStartup } || std.mem.Allocator.Error;

const Context = struct {
    password: []const u8,
};

/// Supply the password only for PAM's hidden prompt. Any other prompt is a
/// configuration we do not understand, so fail instead of guessing.
fn conversation(
    count: c_int,
    messages: [*]const *const PamMessage,
    responses: *?*PamResponse,
    appdata: ?*anyopaque,
) callconv(.c) c_int {
    if (appdata == null or count != 1) {
        return conversation_error;
    }
    const context: *const Context = @ptrCast(@alignCast(appdata.?));
    const message = messages[0];
    if (message.msg_style != prompt_echo_off) {
        return conversation_error;
    }
    const allocated = std.heap.c_allocator.alloc(PamResponse, 1) catch return conversation_error;
    allocated[0] = .{
        .resp = std.heap.c_allocator.dupeSentinel(
            u8,
            context.password,
            0,
        ) catch return conversation_error,
        .resp_retcode = 0,
    };
    responses.* = &allocated[0];
    return success;
}

/// Check the Linux account password. The caller must zero the password buffer
/// after this returns. `io` is unused on Linux; callers use the shared
/// `auth/backend.zig` signature so macOS can supply its own implementation.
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
    var context = Context{ .password = password };
    const callbacks = Conversation{ .conv = conversation, .appdata_ptr = &context };

    var handle: ?*anyopaque = null;
    const start_status = pam_start(service_name, user_z, &callbacks, &handle);
    if (start_status != success or handle == null) {
        return error.DeniedStartup;
    }
    const session = handle.?;

    const auth_status = pam_authenticate(session, 0);
    var status = auth_status;
    if (status == success) {
        status = pam_acct_mgmt(session, 0);
    }
    _ = pam_end(session, status);
    return if (status == success) .ok else .denied;
}

test "an empty password is refused before PAM starts" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const result = check(arena.allocator(), std.testing.io, "anu", "");
    try std.testing.expectError(error.EmptyPassword, result);
}
