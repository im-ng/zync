const builtin = @import("builtin");

pub const api = @import("backend_api.zig");
pub const Backend = api.Backend;
pub const DirectAuth = api.DirectAuth;
pub const Info = api.Info;
pub const StartOptions = api.StartOptions;

/// Compile-time platform backend selection. The server only calls this
/// interface, so Linux desktop modules are never compiled on macOS.
pub const Manager = if (builtin.os.tag == .macos)
    @import("../macos/backend.zig").Manager
else
    @import("linux.zig").Manager;
