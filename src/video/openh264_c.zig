const std = @import("std");
const Plane = @import("convert.zig").Plane;

extern fn zync_openh264_open(
    out: *?*anyopaque,
    width: u32,
    height: u32,
    fps: u32,
    bitrate_kbps: u32,
) c_int;
extern fn zync_openh264_close(handle: *anyopaque) void;
extern fn zync_openh264_last_error() [*:0]const u8;
extern fn zync_openh264_description(
    handle: *const anyopaque,
    out: [*]u8,
    capacity: usize,
    length: *usize,
) c_int;
extern fn zync_openh264_encode(
    handle: *anyopaque,
    y: [*]const u8,
    y_stride: c_int,
    u: [*]const u8,
    u_stride: c_int,
    v: [*]const u8,
    v_stride: c_int,
    pts_us: i64,
    force_keyframe: c_int,
    out: [*]u8,
    out_capacity: usize,
    out_length: *usize,
    keyframe: *c_int,
) c_int;

pub const Error = error{ EncoderFailed, OutputTooLarge };

pub fn lastError() []const u8 {
    return std.mem.span(zync_openh264_last_error());
}

pub const Encoder = struct {
    handle: ?*anyopaque = null,
    width: u32,
    height: u32,
    fps: u32,

    pub fn init(
        width: u32,
        height: u32,
        fps: u32,
        bitrate_kbps: u32,
    ) !Encoder {
        var encoder = Encoder{
            .width = width,
            .height = height,
            .fps = fps,
        };
        const result = zync_openh264_open(
            &encoder.handle,
            width,
            height,
            fps,
            bitrate_kbps,
        );
        if (result != 0 or encoder.handle == null) {
            return error.EncoderFailed;
        }
        return encoder;
    }

    pub fn deinit(self: *Encoder) void {
        if (self.handle) |handle| {
            zync_openh264_close(handle);
            self.handle = null;
        }
    }

    pub fn decoderDescription(self: *Encoder, allocator: std.mem.Allocator) ![]u8 {
        var buffer: [512]u8 = undefined;
        var length: usize = 0;
        if (zync_openh264_description(
            self.handle.?,
            &buffer,
            buffer.len,
            &length,
        ) != 0) {
            return error.EncoderFailed;
        }
        return allocator.dupe(u8, buffer[0..length]);
    }

    pub fn encodeInto(
        self: *Encoder,
        plane: *const Plane,
        pts_us: i64,
        force_keyframe: bool,
        out: []u8,
        keyframe_out: *bool,
    ) !?usize {
        var length: usize = 0;
        var keyframe: c_int = 0;
        const result = zync_openh264_encode(
            self.handle.?,
            plane.y.ptr,
            @intCast(plane.width),
            plane.u.ptr,
            @intCast(plane.width / 2),
            plane.v.ptr,
            @intCast(plane.width / 2),
            pts_us,
            if (force_keyframe) 1 else 0,
            out.ptr,
            out.len,
            &length,
            &keyframe,
        );
        if (result < 0) {
            return if (std.mem.indexOf(u8, lastError(), "larger than") != null)
                error.OutputTooLarge
            else
                error.EncoderFailed;
        }
        if (result == 0) {
            return null;
        }
        keyframe_out.* = keyframe != 0;
        return length;
    }
};
