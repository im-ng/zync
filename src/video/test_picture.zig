const std = @import("std");

/// A small moving pattern used before the real screen capture is wired in.
/// Frames are zlib-compressed RGBA in the raw debug format of the wire
/// protocol, so the browser can draw them with the same code it will use for
/// the real picture later.
pub const width: u32 = 160;
pub const height: u32 = 120;

pub const State = struct {
    frame: u32 = 0,
};

pub const Error = std.mem.Allocator.Error || std.Io.Writer.Error;

/// Produce one compressed frame. The caller owns the returned bytes.
pub fn next(allocator: std.mem.Allocator, state: *State) Error![]u8 {
    const pixels = try allocator.alloc(u8, @as(usize, width) * height * 4);
    defer allocator.free(pixels);

    const phase: usize = state.frame;
    const block_x = (phase * 3) % (width - 40);
    const block_y = (phase * 2) % (height - 40);
    for (0..height) |y| {
        for (0..width) |x| {
            const index = (y * width + x) * 4;
            pixels[index + 0] = @intCast((x + phase) & 0xff);
            pixels[index + 1] = @intCast((y * 2 + phase) & 0xff);
            pixels[index + 2] = @intCast(((x ^ y) + phase * 2) & 0xff);
            pixels[index + 3] = 255;
        }
    }
    // A moving white square makes the motion obvious even at a glance.
    for (block_y..block_y + 40) |y| {
        for (block_x..block_x + 40) |x| {
            const index = (y * width + x) * 4;
            pixels[index] = 255;
            pixels[index + 1] = 255;
            pixels[index + 2] = 255;
        }
    }
    // The low byte of the frame counter lives in the top-left pixel. The
    // browser shows it in the status line as a simple sanity check.
    pixels[0] = @intCast(state.frame & 0xff);
    state.frame +%= 1;

    var output = try std.Io.Writer.Allocating.initCapacity(allocator, 4096);
    errdefer output.deinit();
    const window = try allocator.alloc(u8, std.compress.flate.max_window_len);
    defer allocator.free(window);
    var compressor = try std.compress.flate.Compress.init(
        &output.writer,
        window,
        .zlib,
        .default,
    );
    try compressor.writer.writeAll(pixels);
    try compressor.finish();
    return output.toOwnedSlice();
}

test "compressed test frame starts with a zlib header" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var state = State{};
    const frame = try next(arena.allocator(), &state);
    try std.testing.expect(frame.len > 2);
    try std.testing.expectEqual(0x78, frame[0]);
    try std.testing.expectEqual(1, state.frame);
}
