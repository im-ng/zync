const std = @import("std");
const build_options = @import("build_options");
const impl = if (build_options.gpu) @import("hw_gpu.zig") else @import("hw_stub.zig");

pub const Backend = enum(c_int) {
    auto = 0,
    vaapi = 1,
    nvenc = 2,
};

pub const Error = error{ HwUnavailable, HwEncodeFailed, OutputTooLarge };

pub fn lastError() []const u8 {
    return impl.lastError();
}

pub const Encoder = struct {
    inner: impl.Encoder,

    pub fn init(
        backend: Backend,
        width: u32,
        height: u32,
        fps: u32,
        bitrate_kbps: u32,
    ) !Encoder {
        return .{
            .inner = try impl.Encoder.init(
                @fromBackingInt(@intCast(@backingInt(backend))),
                width,
                height,
                fps,
                bitrate_kbps,
            ),
        };
    }

    pub fn deinit(self: *Encoder) void {
        self.inner.deinit();
    }

    pub fn backendName(self: *const Encoder) []const u8 {
        return self.inner.backendName();
    }

    pub fn decoderDescription(self: *Encoder, allocator: std.mem.Allocator) ![]u8 {
        return self.inner.decoderDescription(allocator);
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
        return self.inner.encodeInto(pixels, stride, pts_us, force_keyframe, out, keyframe);
    }
};
