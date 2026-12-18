const std = @import("std");
const build_options = @import("build_options");
const Plane = @import("convert.zig").Plane;
const impl = if (build_options.vpx) @import("libvpx.zig") else @import("libvpx_stub.zig");

pub const Error = error{ EncoderFailed, OutputTooLarge };

pub fn lastError() []const u8 {
    return impl.lastError();
}

pub const Encoder = struct {
    inner: impl.Encoder,

    pub fn init(
        width: u32,
        height: u32,
        fps: u32,
        bitrate_kbps: u32,
    ) !Encoder {
        return .{
            .inner = try impl.Encoder.init(.vp9, width, height, fps, bitrate_kbps),
        };
    }

    pub fn deinit(self: *Encoder) void {
        self.inner.deinit();
    }

    pub fn encodeInto(
        self: *Encoder,
        plane: *const Plane,
        pts_us: i64,
        force_keyframe: bool,
        out: []u8,
        keyframe_out: *bool,
    ) !?usize {
        return self.inner.encodeInto(plane, pts_us, force_keyframe, out, keyframe_out);
    }
};

test "VP9 encoder produces a keyframe when built with libvpx" {
    if (!build_options.vpx) {
        try std.testing.expectEqualStrings(
            "built without libvpx development libraries (install libvpx-dev)",
            lastError(),
        );
        try std.testing.expectError(error.EncoderFailed, Encoder.init(64, 64, 30, 500));
        return;
    }
    var plane = try Plane.init(std.testing.allocator, 64, 64);
    defer plane.deinit(std.testing.allocator);
    @memset(plane.y, 16);
    @memset(plane.u, 128);
    @memset(plane.v, 128);
    var encoder = try Encoder.init(64, 64, 30, 500);
    defer encoder.deinit();
    const output = try std.testing.allocator.alloc(u8, 64 * 1024);
    defer std.testing.allocator.free(output);
    var keyframe = false;
    const length = (try encoder.encodeInto(&plane, 0, true, output, &keyframe)) orelse
        return error.TestUnexpectedResult;
    try std.testing.expect(length > 0);
    try std.testing.expect(keyframe);
    try std.testing.expectEqualStrings("", lastError());
}
