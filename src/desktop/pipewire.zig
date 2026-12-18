const std = @import("std");
const diag = @import("../diag.zig");

/// The Zig side of the PipeWire glue. `src/c/zync_pw.c` owns every C object;
/// this module only owns the pointers it hands back and forward callbacks.
extern fn zync_pw_start(
    fd: c_int,
    target_serial: ?[*:0]const u8,
    node_id: u32,
    width: u32,
    height: u32,
    max_fps: u32,
    on_frame: ?*const fn (
        ?*anyopaque,
        [*]const u8,
        u32,
        u32,
        u32,
        u32,
        i64,
    ) callconv(.c) void,
    on_state: ?*const fn (?*anyopaque, [*:0]const u8, [*:0]const u8) callconv(.c) void,
    user: ?*anyopaque,
    out: *?*anyopaque,
    diag_enabled: c_int,
) c_int;
extern fn zync_pw_start_default(
    target_serial: ?[*:0]const u8,
    node_id: u32,
    width: u32,
    height: u32,
    max_fps: u32,
    on_frame: ?*const fn (
        ?*anyopaque,
        [*]const u8,
        u32,
        u32,
        u32,
        u32,
        i64,
    ) callconv(.c) void,
    on_state: ?*const fn (?*anyopaque, [*:0]const u8, [*:0]const u8) callconv(.c) void,
    user: ?*anyopaque,
    out: *?*anyopaque,
    diag_enabled: c_int,
) c_int;
extern fn zync_pw_stop(handle: ?*anyopaque) void;
extern fn zync_pw_set_active(handle: ?*anyopaque, active: c_int) void;

pub const Frame = struct {
    pixels: []const u8,
    stride: u32,
    width: u32,
    height: u32,
    /// SPA video format: 8 is BGRx, 12 is BGRA, 2 is I420.
    format: u32,
    pts_ns: i64,
};

pub const Sink = struct {
    user: *anyopaque,
    on_frame: *const fn (*anyopaque, Frame) void,
};

pub const Capture = struct {
    handle: ?*anyopaque = null,
    /// Set by `start` before any callback can run.
    sink: Sink = undefined,
    state: []const u8 = "starting",
    error_text: [256]u8 = undefined,
    error_len: usize = 0,
    frame_count: usize = 0,

    pub fn start(
        fd: i32,
        target_serial: ?[*:0]const u8,
        node_id: u32,
        width: u32,
        height: u32,
        max_fps: u32,
        sink: Sink,
        out: *Capture,
    ) !void {
        out.* = .{ .sink = sink };
        const result = zync_pw_start(
            fd,
            target_serial,
            node_id,
            width,
            height,
            max_fps,
            frameTrampoline,
            stateTrampoline,
            out,
            &out.handle,
            if (diag.on()) 1 else 0,
        );
        if (result != 0) {
            return error.CaptureStartFailed;
        }
    }

    /// Connect to the session's default PipeWire daemon instead of using a
    /// portal-provided remote fd. The greeter probe uses this with Mutter's
    /// direct ScreenCast node id.
    pub fn startDirect(
        target_serial: ?[*:0]const u8,
        node_id: u32,
        width: u32,
        height: u32,
        max_fps: u32,
        sink: Sink,
        out: *Capture,
    ) !void {
        out.* = .{ .sink = sink };
        const result = zync_pw_start_default(
            target_serial,
            node_id,
            width,
            height,
            max_fps,
            frameTrampoline,
            stateTrampoline,
            out,
            &out.handle,
            if (diag.on()) 1 else 0,
        );
        if (result != 0) {
            return error.CaptureStartFailed;
        }
    }

    pub fn stop(self: *Capture) void {
        zync_pw_stop(self.handle);
        self.handle = null;
    }

    pub fn setActive(self: *Capture, active: bool) void {
        if (self.handle) |handle| {
            zync_pw_set_active(handle, if (active) 1 else 0);
        }
    }

    pub fn errorText(self: *const Capture) []const u8 {
        return self.error_text[0..self.error_len];
    }

    fn frameTrampoline(
        user: ?*anyopaque,
        pixels: [*]const u8,
        stride: u32,
        width: u32,
        height: u32,
        format: u32,
        pts_ns: i64,
    ) callconv(.c) void {
        const self: *Capture = @ptrCast(@alignCast(user.?));
        self.frame_count += 1;
        const row_bytes = @as(usize, stride) * height;
        self.sink.on_frame(self.sink.user, .{
            .pixels = pixels[0..row_bytes],
            .stride = stride,
            .width = width,
            .height = height,
            .format = format,
            .pts_ns = pts_ns,
        });
    }

    fn stateTrampoline(
        user: ?*anyopaque,
        state: [*:0]const u8,
        err: [*:0]const u8,
    ) callconv(.c) void {
        const self: *Capture = @ptrCast(@alignCast(user.?));
        self.state = std.mem.span(state);
        const text = std.mem.span(err);
        self.error_len = @min(text.len, self.error_text.len);
        @memcpy(self.error_text[0..self.error_len], text[0..self.error_len]);
    }
};
