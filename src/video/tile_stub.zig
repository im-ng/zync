const unavailable =
    "built without libturbojpeg (install libturbojpeg0-dev)";

pub fn lastError() []const u8 {
    return unavailable;
}

pub const Encoder = struct {
    pub fn init(width: u32, height: u32, quality: u32) !Encoder {
        _ = width;
        _ = height;
        _ = quality;
        return error.TileUnavailable;
    }

    pub fn deinit(self: *Encoder) void {
        _ = self;
    }

    pub fn encodeInto(
        self: *Encoder,
        pixels: []const u8,
        stride: u32,
        force_full: bool,
        out: []u8,
    ) !?usize {
        _ = self;
        _ = pixels;
        _ = stride;
        _ = force_full;
        _ = out;
        return error.TileEncodeFailed;
    }
};
