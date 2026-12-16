const std = @import("std");
const Slot = @import("frame.zig").Slot;

/// Produce a zlib-compressed RGBA frame from the newest captured BGRx frame.
/// This is the raw debug format (format 1) the browser has already proven it
/// can draw, so the live desktop stays visible regardless of codec issues.
pub const Frame = struct { data: []u8, width: u32, height: u32 };

pub fn next(allocator: std.mem.Allocator, slot: *Slot, seen: *u64) !?Frame {
    // Allocate a maximum-size staging buffer once; the snapshot tells us the
    // dimensions that match the copied pixels.
    var source = try allocator.alloc(u8, 1920 * 4 * 1080);
    defer allocator.free(source);
    const dimensions = slot.latestSnapshot(source, seen) orelse return null;
    const width: usize = dimensions.width;
    const height: usize = dimensions.height;
    if (width == 0 or height == 0) {
        return null;
    }

    var rgba = try allocator.alloc(u8, width * height * 4);
    defer allocator.free(rgba);
    for (0..height) |y| {
        const row = source[y * @as(usize, dimensions.stride) ..][0 .. width * 4];
        const out_row = rgba[y * width * 4 ..][0 .. width * 4];
        for (0..width) |x| {
            const p = x * 4;
            out_row[p] = row[p + 2];
            out_row[p + 1] = row[p + 1];
            out_row[p + 2] = row[p];
            out_row[p + 3] = 255;
        }
    }

    var output = try std.Io.Writer.Allocating.initCapacity(allocator, 4096);
    errdefer output.deinit();
    const window = try allocator.alloc(u8, std.compress.flate.max_window_len);
    defer allocator.free(window);
    var compressor = try std.compress.flate.Compress.init(&output.writer, window, .zlib, .fastest);
    try compressor.writer.writeAll(rgba);
    try compressor.finish();
    return .{
        .data = try output.toOwnedSlice(),
        .width = dimensions.width,
        .height = dimensions.height,
    };
}
