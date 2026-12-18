const std = @import("std");
const tj = @import("turbojpeg_bindings");

pub const Error = error{ TileUnavailable, TileEncodeFailed };

const tile_size: u32 = 256;

const State = struct {
    tjpeg: tj.tjhandle,
    width: u32,
    height: u32,
    stride: u32,
    quality: u32,
    previous: []u8,
    previous_valid: bool,
    jpeg_buffer: [*c]u8,
    jpeg_size: c_ulong,
};

var last_error: [256]u8 = undefined;
var last_error_length: usize = 0;

fn setErrorSlice(message: []const u8) void {
    const length = @min(message.len, last_error.len);
    @memcpy(last_error[0..length], message[0..length]);
    last_error_length = length;
}

fn setError(comptime format: []const u8, args: anytype) void {
    if (std.fmt.bufPrint(last_error[0..], format, args)) |written| {
        last_error_length = written.len;
    } else |_| {
        setErrorSlice("libturbojpeg encoder error");
    }
}

fn turbojpegError() void {
    const ptr = tj.tjGetErrorStr();
    if (ptr == null) {
        setErrorSlice("unknown libturbojpeg error");
        return;
    }
    setError("{s}", .{std.mem.span(@as([*:0]const u8, @ptrCast(ptr)))});
}

pub fn lastError() []const u8 {
    return last_error[0..last_error_length];
}

fn tileChanged(
    state: *const State,
    pixels: []const u8,
    x: u32,
    y: u32,
    tile_width: u32,
    tile_height: u32,
) bool {
    const row_bytes: usize = @as(usize, tile_width) * 4;
    const source_stride: usize = @as(usize, state.stride);
    var row: u32 = 0;
    while (row < tile_height) : (row += 1) {
        const current_offset = (@as(usize, y) + row) * source_stride + @as(usize, x) * 4;
        const previous_offset = (@as(usize, y) + row) * source_stride + @as(usize, x) * 4;
        if (!std.mem.eql(
            u8,
            pixels[current_offset..][0..row_bytes],
            state.previous[previous_offset..][0..row_bytes],
        )) {
            return true;
        }
    }
    return false;
}

fn saveTile(
    state: *State,
    pixels: []const u8,
    x: u32,
    y: u32,
    tile_width: u32,
    tile_height: u32,
) void {
    const row_bytes: usize = @as(usize, tile_width) * 4;
    const source_stride: usize = @as(usize, state.stride);
    var row: u32 = 0;
    while (row < tile_height) : (row += 1) {
        const current_offset = (@as(usize, y) + row) * source_stride + @as(usize, x) * 4;
        const previous_offset = (@as(usize, y) + row) * source_stride + @as(usize, x) * 4;
        @memcpy(
            state.previous[previous_offset..][0..row_bytes],
            pixels[current_offset..][0..row_bytes],
        );
    }
}

fn writeU16(out: []u8, position: *usize, value: u16) void {
    out[position.*] = @intCast(value >> 8);
    out[position.* + 1] = @intCast(value);
    position.* += 2;
}

fn writeU32(out: []u8, position: *usize, value: u32) void {
    out[position.*] = @intCast(value >> 24);
    out[position.* + 1] = @intCast(value >> 16);
    out[position.* + 2] = @intCast(value >> 8);
    out[position.* + 3] = @intCast(value);
    position.* += 4;
}

pub const Encoder = struct {
    state: ?*State = null,

    pub fn init(width: u32, height: u32, quality: u32) !Encoder {
        last_error_length = 0;
        const stride = width * 4;
        const state = std.heap.c_allocator.create(State) catch {
            setError("out of memory", .{});
            return error.TileUnavailable;
        };
        state.* = .{
            .tjpeg = null,
            .width = width,
            .height = height,
            .stride = stride,
            .quality = if (quality == 0) 75 else quality,
            .previous = &.{},
            .previous_valid = false,
            .jpeg_buffer = null,
            .jpeg_size = 0,
        };

        state.tjpeg = tj.tjInitCompress();
        if (state.tjpeg == null) {
            turbojpegError();
            std.heap.c_allocator.destroy(state);
            return error.TileUnavailable;
        }

        const previous = std.heap.c_allocator.alloc(u8, @as(usize, stride) * @as(usize, height)) catch {
            _ = tj.tjDestroy(state.tjpeg);
            setError("out of memory", .{});
            std.heap.c_allocator.destroy(state);
            return error.TileUnavailable;
        };
        @memset(previous, 0);
        state.previous = previous;
        return .{ .state = state };
    }

    pub fn deinit(self: *Encoder) void {
        if (self.state) |state| {
            if (state.tjpeg != null) {
                _ = tj.tjDestroy(state.tjpeg);
            }
            if (state.jpeg_buffer != null) {
                tj.tjFree(state.jpeg_buffer);
            }
            if (state.previous.len > 0) {
                std.heap.c_allocator.free(state.previous);
            }
            std.heap.c_allocator.destroy(state);
            self.state = null;
        }
    }

    pub fn encodeInto(
        self: *Encoder,
        pixels: []const u8,
        stride: u32,
        force_full: bool,
        out: []u8,
    ) !?usize {
        const state = self.state orelse return error.TileEncodeFailed;
        if (stride != state.stride) {
            setError("frame size changed", .{});
            return error.TileEncodeFailed;
        }
        if (out.len < 4) {
            setError("output buffer too small", .{});
            return error.TileEncodeFailed;
        }
        var full = force_full;
        if (!state.previous_valid) full = true;
        var position: usize = 4;
        var count: u32 = 0;
        var y: u32 = 0;
        while (y < state.height) : (y += tile_size) {
            const tile_height = if (y + tile_size <= state.height)
                tile_size
            else
                state.height - y;
            var x: u32 = 0;
            while (x < state.width) : (x += tile_size) {
                const tile_width = if (x + tile_size <= state.width)
                    tile_size
                else
                    state.width - x;
                if (!full and !tileChanged(state, pixels, x, y, tile_width, tile_height)) {
                    continue;
                }
                const source_offset = @as(usize, y) * @as(usize, stride) + @as(usize, x) * 4;
                const result = tj.tjCompress2(
                    state.tjpeg,
                    pixels.ptr + source_offset,
                    @intCast(tile_width),
                    @intCast(stride),
                    @intCast(tile_height),
                    tj.TJPF_BGRX,
                    &state.jpeg_buffer,
                    &state.jpeg_size,
                    tj.TJSAMP_420,
                    @intCast(state.quality),
                    tj.TJFLAG_FASTDCT,
                );
                if (result < 0) {
                    turbojpegError();
                    state.previous_valid = false;
                    return error.TileEncodeFailed;
                }
                const jpeg_size: usize = @intCast(state.jpeg_size);
                if (position + 12 + jpeg_size > out.len) {
                    setError("tile packet does not fit in the frame buffer", .{});
                    state.previous_valid = false;
                    return error.TileEncodeFailed;
                }
                writeU16(out, &position, @intCast(x));
                writeU16(out, &position, @intCast(y));
                writeU16(out, &position, @intCast(tile_width));
                writeU16(out, &position, @intCast(tile_height));
                writeU32(out, &position, @intCast(jpeg_size));
                if (jpeg_size > 0) {
                    const jpeg_ptr = state.jpeg_buffer orelse {
                        setError("libturbojpeg returned an empty output buffer", .{});
                        state.previous_valid = false;
                        return error.TileEncodeFailed;
                    };
                    const source: [*]const u8 = @ptrCast(jpeg_ptr);
                    @memcpy(out[position..][0..jpeg_size], source[0..jpeg_size]);
                }
                position += jpeg_size;
                saveTile(state, pixels, x, y, tile_width, tile_height);
                count += 1;
            }
        }
        if (count == 0) return null;
        out[0] = @intCast(count >> 24);
        out[1] = @intCast(count >> 16);
        out[2] = @intCast(count >> 8);
        out[3] = @intCast(count);
        state.previous_valid = true;
        return position;
    }
};
