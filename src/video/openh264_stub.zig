const std = @import("std");
const Plane = @import("convert.zig").Plane;

pub const Error = error{ EncoderFailed, OutputTooLarge };

const unavailable =
    "built without OpenH264 development libraries (install libopenh264-dev)";

pub fn lastError() []const u8 {
    return unavailable;
}

pub const Encoder = struct {
    pub fn init(
        width: u32,
        height: u32,
        fps: u32,
        bitrate_kbps: u32,
    ) !Encoder {
        _ = width;
        _ = height;
        _ = fps;
        _ = bitrate_kbps;
        return error.EncoderFailed;
    }

    pub fn deinit(self: *Encoder) void {
        _ = self;
    }

    pub fn decoderDescription(self: *Encoder, allocator: std.mem.Allocator) ![]u8 {
        _ = self;
        _ = allocator;
        return error.EncoderFailed;
    }

    pub fn encodeInto(
        self: *Encoder,
        plane: *const Plane,
        pts_us: i64,
        force_keyframe: bool,
        out: []u8,
        keyframe_out: *bool,
    ) !?usize {
        _ = self;
        _ = plane;
        _ = pts_us;
        _ = force_keyframe;
        _ = out;
        keyframe_out.* = false;
        return error.EncoderFailed;
    }
};
