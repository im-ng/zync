const std = @import("std");

extern fn zync_vaapi_open(
    out: *?*anyopaque,
    width: u32,
    height: u32,
    fps: u32,
    bitrate_kbps: u32,
) c_int;
extern fn zync_vaapi_close(handle: *anyopaque) void;
extern fn zync_vaapi_last_error() [*:0]const u8;
extern fn zync_vaapi_description(
    handle: *const anyopaque,
    out: [*]u8,
    capacity: usize,
    length: *usize,
) c_int;
extern fn zync_vaapi_encode(
    handle: *anyopaque,
    pixels: [*]const u8,
    stride: u32,
    pts_us: i64,
    force_keyframe: c_int,
    out: [*]u8,
    out_capacity: usize,
    out_length: *usize,
    keyframe: *c_int,
) c_int;

pub fn open(width: u32, height: u32, fps: u32, bitrate_kbps: u32) ?*anyopaque {
    var handle: ?*anyopaque = null;
    if (zync_vaapi_open(&handle, width, height, fps, bitrate_kbps) == 0 and handle != null) {
        return handle;
    }
    return null;
}

pub fn close(handle: *anyopaque) void {
    zync_vaapi_close(handle);
}

pub fn lastError() []const u8 {
    return std.mem.span(zync_vaapi_last_error());
}

pub fn description(handle: *const anyopaque, out: []u8, length: *usize) c_int {
    return zync_vaapi_description(handle, out.ptr, out.len, length);
}

pub fn encode(
    handle: *anyopaque,
    pixels: []const u8,
    stride: u32,
    pts_us: i64,
    force_keyframe: bool,
    out: []u8,
    out_length: *usize,
    keyframe: *c_int,
) c_int {
    return zync_vaapi_encode(
        handle,
        pixels.ptr,
        stride,
        pts_us,
        if (force_keyframe) 1 else 0,
        out.ptr,
        out.len,
        out_length,
        keyframe,
    );
}
