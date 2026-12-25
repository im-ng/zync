const std = @import("std");
const Config = @import("../config.zig").Config;
const Slot = @import("../video/frame.zig").Slot;
const EncodedSlot = @import("../video/frame.zig").EncodedSlot;
const LiveRegistry = @import("../video/frame.zig").LiveRegistry;
const InjectorRegistry = @import("../input/inject.zig").Registry;

/// Desktop capture backends. Linux uses the GNOME portal or direct Mutter;
/// macOS replaces these with ScreenCaptureKit behind the same manager API.
pub const Backend = enum {
    portal,
    mutter,
};

pub const DirectAuth = union(enum) {
    pam,
    credential_file: []const u8,
};

pub const Info = struct {
    width: u32 = 0,
    height: u32 = 0,
    fps: u32 = 30,
    description: []const u8 = "",
};

pub const StartOptions = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    slot: *Slot,
    encoded: *EncodedSlot,
    injectors: *InjectorRegistry,
    lives: *LiveRegistry,
    dbus_address: ?[]const u8,
    home: []const u8,
    config: Config,
    backend: Backend,
    watch_handoff: bool,
    shutdown: *std.atomic.Value(bool),
};
