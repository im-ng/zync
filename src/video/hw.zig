const std = @import("std");

pub const Backend = enum(c_int) {
    auto = 0,
    vaapi = 1,
    nvenc = 2,
};

extern fn zync_hw_open(
    out: *?*anyopaque,
    backend: c_int,
    width: u32,
    height: u32,
    fps: u32,
    bitrate_kbps: u32,
) c_int;
extern fn zync_hw_close(handle: *anyopaque) void;
extern fn zync_hw_backend_name(handle: *const anyopaque) [*:0]const u8;
extern fn zync_hw_last_error() [*:0]const u8;
extern fn zync_hw_description(
    handle: *const anyopaque,
    out: [*]u8,
    capacity: usize,
    length: *usize,
) c_int;
extern fn zync_hw_encode(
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

pub const Error = error{ HwUnavailable, HwEncodeFailed, OutputTooLarge };

pub fn lastError() []const u8 {
    return std.mem.span(zync_hw_last_error());
}

pub const Encoder = struct {
    handle: ?*anyopaque = null,

    pub fn init(
        backend: Backend,
        width: u32,
        height: u32,
        fps: u32,
        bitrate_kbps: u32,
    ) !Encoder {
        var handle: ?*anyopaque = null;
        const result = zync_hw_open(
            &handle,
            @backingInt(backend),
            width,
            height,
            fps,
            bitrate_kbps,
        );
        if (result != 0 or handle == null) {
            return error.HwUnavailable;
        }
        return .{ .handle = handle };
    }

    pub fn deinit(self: *Encoder) void {
        if (self.handle) |handle| {
            zync_hw_close(handle);
            self.handle = null;
        }
    }

    pub fn backendName(self: *const Encoder) []const u8 {
        return std.mem.span(zync_hw_backend_name(self.handle.?));
    }

    pub fn decoderDescription(self: *Encoder, allocator: std.mem.Allocator) ![]u8 {
        var buffer: [512]u8 = undefined;
        var length: usize = 0;
        if (zync_hw_description(self.handle.?, &buffer, buffer.len, &length) != 0) {
            return error.HwEncodeFailed;
        }
        return allocator.dupe(u8, buffer[0..length]);
    }

    pub fn encodeInto(
        self: *Encoder,
        pixels: []const u8,
        stride: u32,
        pts_us: i64,
        force_keyframe: bool,
        out: []u8,
        keyframe: *bool,
    ) !?usize {
        var length: usize = 0;
        var key: c_int = 0;
        const result = zync_hw_encode(
            self.handle.?,
            pixels.ptr,
            stride,
            pts_us,
            if (force_keyframe) 1 else 0,
            out.ptr,
            out.len,
            &length,
            &key,
        );
        if (result < 0) {
            return error.HwEncodeFailed;
        }
        if (result == 0) {
            return null;
        }
        keyframe.* = key != 0;
        return length;
    }
};
