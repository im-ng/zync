const std = @import("std");

pub const Backend = enum(c_int) {
    auto = 0,
    vaapi = 1,
    nvenc = 2,
};

pub const Error = error{ HwUnavailable, HwEncodeFailed, OutputTooLarge };

pub fn lastError() []const u8 {
    return "built with -Dgpu=false (hardware H.264 disabled)";
}

pub const Encoder = struct {
    pub fn init(
        backend: Backend,
        width: u32,
        height: u32,
        fps: u32,
        bitrate_kbps: u32,
    ) !Encoder {
        _ = backend;
        _ = width;
        _ = height;
        _ = fps;
        _ = bitrate_kbps;
        return error.HwUnavailable;
    }

    pub fn deinit(self: *Encoder) void {
        _ = self;
    }

    pub fn backendName(self: *const Encoder) []const u8 {
        _ = self;
        return "none";
    }

    pub fn decoderDescription(self: *Encoder, allocator: std.mem.Allocator) ![]u8 {
        _ = self;
        _ = allocator;
        return error.HwEncodeFailed;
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
        _ = self;
        _ = pixels;
        _ = stride;
        _ = pts_us;
        _ = force_keyframe;
        _ = out;
        keyframe.* = false;
        return error.HwEncodeFailed;
    }
};
