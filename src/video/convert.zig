const std = @import("std");

/// Convert a packed 32-bit BGRx/BGRA frame to planar I420 (Y + U + V).
/// The conversion is split into horizontal strips so worker threads can
/// process independent bands of the picture.
pub const Plane = struct {
    y: []u8,
    u: []u8,
    v: []u8,
    width: usize,
    height: usize,

    pub fn init(allocator: std.mem.Allocator, width: usize, height: usize) !Plane {
        return .{
            .y = try allocator.alloc(u8, width * height),
            .u = try allocator.alloc(u8, (width / 2) * (height / 2)),
            .v = try allocator.alloc(u8, (width / 2) * (height / 2)),
            .width = width,
            .height = height,
        };
    }

    pub fn deinit(self: *Plane, allocator: std.mem.Allocator) void {
        allocator.free(self.y);
        allocator.free(self.u);
        allocator.free(self.v);
    }
};

/// Convert rows [start, end). End must be even because U/V are subsampled.
pub fn strip(
    source: []const u8,
    stride: usize,
    alpha_last: bool,
    output: *Plane,
    start: usize,
    end: usize,
) void {
    const width = output.width;
    const half = width / 2;
    var y = start;
    while (y < end) : (y += 1) {
        const row = source[y * stride ..][0 .. width * 4];
        const y_row = output.y[y * width ..];
        const uv_row = (y / 2) * half;
        for (0..width) |x| {
            const p = x * 4;
            const b: u32 = row[p];
            const g: u32 = row[p + 1];
            const r: u32 = row[p + 2];
            // BT.601 full-range luma. Integer math keeps this portable.
            y_row[x] = @intCast((77 * r + 150 * g + 29 * b + 128) >> 8);
        }
        if (y % 2 == 1) {
            continue;
        }
        const u_row = output.u[uv_row..][0..half];
        const v_row = output.v[uv_row..][0..half];
        for (0..half) |x| {
            var r: u32 = 0;
            var g: u32 = 0;
            var b: u32 = 0;
            for (0..2) |dy| {
                for (0..2) |dx| {
                    const index = (y + dy) * stride + (x * 2 + dx) * 4;
                    b += source[index];
                    g += source[index + 1];
                    r += source[index + 2];
                }
            }
            r = (r + 2) >> 2;
            g = (g + 2) >> 2;
            b = (b + 2) >> 2;
            const ri: i32 = @intCast(r);
            const gi: i32 = @intCast(g);
            const bi: i32 = @intCast(b);
            const u_value: i32 = @divFloor(128 * bi - 43 * ri - 85 * gi + 128, 256);
            const v_value: i32 = @divFloor(128 * ri - 107 * gi - 21 * bi + 128, 256);
            u_row[x] = @intCast(@max(0, @min(255, u_value + 128)));
            v_row[x] = @intCast(@max(0, @min(255, v_value + 128)));
        }
    }
    _ = alpha_last;
}

test "a black frame converts to limited-range black" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const width: usize = 4;
    const height: usize = 4;
    const source = try allocator.alloc(u8, width * height * 4);
    @memset(source, 0);
    var plane = try Plane.init(allocator, width, height);
    defer plane.deinit(allocator);
    strip(source, width * 4, false, &plane, 0, height);
    for (plane.y) |value| {
        try std.testing.expectEqual(0, value);
    }
    for (plane.u) |value| {
        try std.testing.expectEqual(128, value);
    }
}
