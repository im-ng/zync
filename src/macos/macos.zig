const std = @import("std");

pub const CaptureFrameCallback = *const fn (
    bgra: [*]const u8,
    width: u32,
    height: u32,
    stride: u32,
    pts_us: i64,
    ctx: ?*anyopaque,
) callconv(.c) void;

extern fn zync_macos_screen_capture_preflight() c_int;
extern fn zync_macos_screen_capture_request() c_int;
extern fn zync_macos_screen_capture_screenshot(
    pixels: *?[*]u8,
    width: *u32,
    height: *u32,
    err: [*]u8,
    errcap: usize,
) c_int;
extern fn zync_macos_free(ptr: ?*anyopaque) void;
extern fn zync_macos_display_info(
    width_pts: *f64,
    height_pts: *f64,
    origin_x: *f64,
    origin_y: *f64,
    width_px: *u32,
    height_px: *u32,
) void;
extern fn zync_macos_capture_start(
    width: u32,
    height: u32,
    fps: u32,
    cb: CaptureFrameCallback,
    ctx: ?*anyopaque,
    out_handle: *?*anyopaque,
    err: [*]u8,
    errcap: usize,
) c_int;
extern fn zync_macos_capture_set_active(
    handle: ?*anyopaque,
    active: c_int,
    err: [*]u8,
    errcap: usize,
) c_int;
extern fn zync_macos_capture_stop(handle: ?*anyopaque) void;
extern fn zync_macos_accessibility_trusted(prompt: c_int) c_int;
extern fn zync_macos_pointer_move_norm(nx: f64, ny: f64) c_int;
extern fn zync_macos_pointer_button(button: c_int, down: c_int) c_int;
extern fn zync_macos_pointer_scroll(axis: c_int, steps: c_int) c_int;
extern fn zync_macos_key_event(keycode: u16, down: c_int, modifiers: u32) c_int;
extern fn zync_macos_pointer_location(x: *f64, y: *f64) void;
extern fn zync_macos_verify_password(
    user: [*:0]const u8,
    password: [*:0]const u8,
    err: [*]u8,
    errcap: usize,
) c_int;

pub const ErrorBuffer = struct {
    buffer: [512]u8 = undefined,

    pub fn init(self: *ErrorBuffer) void {
        self.buffer[0] = 0;
    }

    pub fn text(self: *const ErrorBuffer) []const u8 {
        const raw: [*:0]const u8 = @ptrCast(&self.buffer);
        return std.mem.span(raw);
    }
};

pub fn screenCapturePreflight() bool {
    return zync_macos_screen_capture_preflight() != 0;
}

pub fn screenCaptureRequest() bool {
    return zync_macos_screen_capture_request() != 0;
}

pub const Screenshot = struct {
    pixels: []u8,
    width: u32,
    height: u32,

    pub fn deinit(self: *Screenshot) void {
        zync_macos_free(@ptrCast(self.pixels.ptr));
        self.pixels = &.{};
    }
};

pub fn screenshot(err: *ErrorBuffer) ?Screenshot {
    err.init();
    var pixels: ?[*]u8 = null;
    var width: u32 = 0;
    var height: u32 = 0;
    if (zync_macos_screen_capture_screenshot(
        &pixels,
        &width,
        &height,
        &err.buffer,
        err.buffer.len,
    ) != 0 or pixels == null) {
        return null;
    }
    const length = @as(usize, width) * @as(usize, height) * 4;
    return .{
        .pixels = pixels.?[0..length],
        .width = width,
        .height = height,
    };
}

pub const DisplayInfo = struct {
    width_pts: f64,
    height_pts: f64,
    origin_x: f64,
    origin_y: f64,
    width_px: u32,
    height_px: u32,
};

pub fn displayInfo() DisplayInfo {
    var info: DisplayInfo = undefined;
    zync_macos_display_info(
        &info.width_pts,
        &info.height_pts,
        &info.origin_x,
        &info.origin_y,
        &info.width_px,
        &info.height_px,
    );
    return info;
}

pub fn captureStart(
    width: u32,
    height: u32,
    fps: u32,
    callback: CaptureFrameCallback,
    context: ?*anyopaque,
    err: *ErrorBuffer,
) ?*anyopaque {
    err.init();
    var handle: ?*anyopaque = null;
    if (zync_macos_capture_start(
        width,
        height,
        fps,
        callback,
        context,
        &handle,
        &err.buffer,
        err.buffer.len,
    ) != 0 or handle == null) {
        return null;
    }
    return handle;
}

pub fn captureSetActive(handle: ?*anyopaque, active: bool, err: *ErrorBuffer) bool {
    err.init();
    return zync_macos_capture_set_active(
        handle,
        if (active) 1 else 0,
        &err.buffer,
        err.buffer.len,
    ) == 0;
}

pub fn captureStop(handle: ?*anyopaque) void {
    zync_macos_capture_stop(handle);
}

pub fn accessibilityTrusted(prompt: bool) bool {
    return zync_macos_accessibility_trusted(if (prompt) 1 else 0) != 0;
}

pub fn pointerMove(nx: f64, ny: f64) bool {
    return zync_macos_pointer_move_norm(nx, ny) == 0;
}

pub fn pointerButton(button: c_int, down: bool) bool {
    return zync_macos_pointer_button(button, if (down) 1 else 0) == 0;
}

pub fn pointerScroll(axis: c_int, steps: c_int) bool {
    return zync_macos_pointer_scroll(axis, steps) == 0;
}

pub fn keyEvent(keycode: u16, down: bool, modifiers: u32) bool {
    return zync_macos_key_event(keycode, if (down) 1 else 0, modifiers) == 0;
}

pub fn pointerLocation() struct { x: f64, y: f64 } {
    var x: f64 = 0;
    var y: f64 = 0;
    zync_macos_pointer_location(&x, &y);
    return .{ .x = x, .y = y };
}

pub const AuthResult = enum { ok, denied, failed };

pub fn verifyPassword(
    allocator: std.mem.Allocator,
    user: []const u8,
    password: []const u8,
    err: *ErrorBuffer,
) !AuthResult {
    err.init();
    const user_z = try allocator.dupeSentinel(u8, user, 0);
    defer allocator.free(user_z);
    const password_z = try allocator.dupeSentinel(u8, password, 0);
    defer {
        @memset(@constCast(password_z), 0);
        allocator.free(password_z);
    }
    return switch (zync_macos_verify_password(
        user_z,
        password_z,
        &err.buffer,
        err.buffer.len,
    )) {
        0 => .ok,
        1 => .denied,
        else => .failed,
    };
}

pub const VtOutputCallback = *const fn (
    status: c_int,
    data: ?[*]const u8,
    length: usize,
    keyframe: c_int,
    pts_us: i64,
    ctx: ?*anyopaque,
) callconv(.c) void;

pub const VtEncoder = struct {
    handle: *anyopaque,

    pub fn open(
        width: u32,
        height: u32,
        fps: u32,
        bitrate_kbps: u32,
        err: *ErrorBuffer,
    ) ?VtEncoder {
        err.init();
        var handle: ?*anyopaque = null;
        if (zync_vt_open(
            width,
            height,
            fps,
            bitrate_kbps,
            &handle,
            &err.buffer,
            err.buffer.len,
        ) != 0 or handle == null) {
            return null;
        }
        return .{ .handle = handle.? };
    }

    pub fn deinit(self: *VtEncoder) void {
        zync_vt_close(self.handle);
        self.handle = undefined;
    }

    pub fn description(self: *VtEncoder, out: []u8, err: *ErrorBuffer) ?usize {
        err.init();
        var length: usize = 0;
        const result = zync_vt_description(
            self.handle,
            out.ptr,
            out.len,
            &length,
            &err.buffer,
            err.buffer.len,
        );
        if (result < 0) {
            return null;
        }
        if (result == 0) {
            return 0;
        }
        return length;
    }

    pub fn setCallback(self: *VtEncoder, callback: VtOutputCallback, context: ?*anyopaque) bool {
        return zync_vt_set_callback(self.handle, callback, context) == 0;
    }

    pub fn encodeAsync(
        self: *VtEncoder,
        bgra: []const u8,
        stride: u32,
        pts_us: i64,
        force_keyframe: bool,
        err: *ErrorBuffer,
    ) bool {
        err.init();
        return zync_vt_encode_async(
            self.handle,
            bgra.ptr,
            stride,
            pts_us,
            if (force_keyframe) 1 else 0,
            &err.buffer,
            err.buffer.len,
        ) == 0;
    }

    pub fn encode(
        self: *VtEncoder,
        bgra: []const u8,
        stride: u32,
        pts_us: i64,
        force_keyframe: bool,
        out: []u8,
        keyframe: *bool,
        err: *ErrorBuffer,
    ) ?usize {
        err.init();
        var length: usize = 0;
        var is_key: c_int = 0;
        const result = zync_vt_encode(
            self.handle,
            bgra.ptr,
            stride,
            pts_us,
            if (force_keyframe) 1 else 0,
            out.ptr,
            out.len,
            &length,
            &is_key,
            &err.buffer,
            err.buffer.len,
        );
        if (result < 0) {
            return null;
        }
        keyframe.* = is_key != 0;
        return length;
    }
};

extern fn zync_vt_open(
    width: u32,
    height: u32,
    fps: u32,
    bitrate_kbps: u32,
    out: *?*anyopaque,
    err: [*]u8,
    errcap: usize,
) c_int;
extern fn zync_vt_close(enc: *anyopaque) void;
extern fn zync_vt_set_callback(
    enc: *anyopaque,
    cb: VtOutputCallback,
    ctx: ?*anyopaque,
) c_int;
extern fn zync_vt_encode_async(
    enc: *anyopaque,
    bgra: [*]const u8,
    stride: u32,
    pts_us: i64,
    force_keyframe: c_int,
    err: [*]u8,
    errcap: usize,
) c_int;
extern fn zync_vt_description(
    enc: *anyopaque,
    out: [*]u8,
    capacity: usize,
    length: *usize,
    err: [*]u8,
    errcap: usize,
) c_int;
extern fn zync_vt_encode(
    enc: *anyopaque,
    bgra: [*]const u8,
    stride: u32,
    pts_us: i64,
    force_keyframe: c_int,
    out: [*]u8,
    out_capacity: usize,
    out_length: *usize,
    keyframe: *c_int,
    err: [*]u8,
    errcap: usize,
) c_int;
