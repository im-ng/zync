const std = @import("std");

extern fn zync_tile_open(
    out: *?*anyopaque,
    width: u32,
    height: u32,
    quality: u32,
) c_int;
extern fn zync_tile_close(handle: *anyopaque) void;
extern fn zync_tile_last_error() [*:0]const u8;
extern fn zync_tile_encode(
    handle: *anyopaque,
    pixels: [*]const u8,
    stride: u32,
    width: u32,
    height: u32,
    force_full: c_int,
    out: [*]u8,
    out_capacity: usize,
    out_length: *usize,
) c_int;

pub const Error = error{ TileUnavailable, TileEncodeFailed };

pub fn lastError() []const u8 {
    return std.mem.span(zync_tile_last_error());
}

pub const Encoder = struct {
    handle: ?*anyopaque = null,
    width: u32,
    height: u32,

    pub fn init(width: u32, height: u32, quality: u32) !Encoder {
        var handle: ?*anyopaque = null;
        if (zync_tile_open(&handle, width, height, quality) != 0 or handle == null) {
            return error.TileUnavailable;
        }
        return .{ .handle = handle, .width = width, .height = height };
    }

    pub fn deinit(self: *Encoder) void {
        if (self.handle) |handle| {
            zync_tile_close(handle);
            self.handle = null;
        }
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
        var length: usize = 0;
        const result = zync_tile_encode(
            self.handle.?,
            pixels.ptr,
            stride,
            self.width,
            self.height,
            if (force_full) 1 else 0,
            out.ptr,
            out.len,
            &length,
        );
        if (result < 0) {
            return error.TileEncodeFailed;
        }
        if (result == 0) {
            return null;
        }
        return length;
    }
};
