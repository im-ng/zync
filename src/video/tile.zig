const std = @import("std");
const build_options = @import("build_options");
const impl = if (build_options.tiles) @import("tile_turbojpeg.zig") else @import("tile_stub.zig");

pub const Error = error{ TileUnavailable, TileEncodeFailed };

pub fn lastError() []const u8 {
    return impl.lastError();
}

pub const Encoder = struct {
    inner: impl.Encoder,

    pub fn init(width: u32, height: u32, quality: u32) !Encoder {
        return .{ .inner = try impl.Encoder.init(width, height, quality) };
    }

    pub fn deinit(self: *Encoder) void {
        self.inner.deinit();
    }

    pub fn backendName(self: *const Encoder) []const u8 {
        _ = self;
        return "tiles (jpeg)";
    }

    pub fn encodeInto(
        self: *Encoder,
        pixels: []const u8,
        stride: u32,
        force_full: bool,
        out: []u8,
    ) !?usize {
        return self.inner.encodeInto(pixels, stride, force_full, out);
    }
};

test "tile encoder packs changed JPEG tiles" {
    if (!build_options.tiles) {
        try std.testing.expectEqualStrings(
            "built without libturbojpeg (install libturbojpeg0-dev)",
            lastError(),
        );
        try std.testing.expectError(error.TileUnavailable, Encoder.init(64, 64, 75));
        return;
    }
    const allocator = std.testing.allocator;
    var encoder = try Encoder.init(64, 64, 75);
    defer encoder.deinit();
    const pixels = try allocator.alloc(u8, 64 * 64 * 4);
    defer allocator.free(pixels);
    @memset(pixels, 0);
    const out = try allocator.alloc(u8, 1024 * 1024);
    defer allocator.free(out);

    const first = (try encoder.encodeInto(pixels, 64 * 4, false, out)) orelse
        return error.TestUnexpectedResult;
    try std.testing.expect(first > 4);
    try std.testing.expectEqual(@as(u8, 0), out[0]);
    try std.testing.expectEqual(@as(u8, 0), out[1]);
    try std.testing.expectEqual(@as(u8, 0), out[2]);
    try std.testing.expectEqual(@as(u8, 1), out[3]);

    try std.testing.expect((try encoder.encodeInto(pixels, 64 * 4, false, out)) == null);

    pixels[0] = 255;
    const second = (try encoder.encodeInto(pixels, 64 * 4, false, out)) orelse
        return error.TestUnexpectedResult;
    try std.testing.expect(second > 4);
    try std.testing.expectError(
        error.TileEncodeFailed,
        encoder.encodeInto(pixels, 32 * 4, false, out),
    );
}
