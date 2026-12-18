pub fn open(width: u32, height: u32, fps: u32, bitrate_kbps: u32) ?*anyopaque {
    _ = width;
    _ = height;
    _ = fps;
    _ = bitrate_kbps;
    return null;
}

pub fn close(handle: *anyopaque) void {
    _ = handle;
}

pub fn lastError() []const u8 {
    return "built without VA-API development libraries (install libva-dev)";
}

pub fn description(handle: *const anyopaque, out: []u8, length: *usize) c_int {
    _ = handle;
    _ = out;
    _ = length;
    return -1;
}

pub fn encode(
    handle: *anyopaque,
    pixels: []const u8,
    stride: u32,
    pts_us: i64,
    force_keyframe: bool,
    out: []u8,
    out_length: *usize,
    keyframe: *c_int,
) c_int {
    _ = handle;
    _ = pixels;
    _ = stride;
    _ = pts_us;
    _ = force_keyframe;
    _ = out;
    _ = out_length;
    _ = keyframe;
    return -1;
}
