const std = @import("std");
const annexb = @import("annexb.zig");
const Plane = @import("convert.zig").Plane;

/// Must match x264_nal_t exactly; the C wrapper casts x264's array to this.
const CodecNal = extern struct {
    ref_idc: c_int,
    nal_type: c_int,
    long_startcode: c_int,
    first_mb: c_int,
    last_mb: c_int,
    payload_len: c_int,
    payload: ?[*]u8,
    padding: c_int,
};

extern fn zync_x264_open(
    out: *?*anyopaque,
    width: c_int,
    height: c_int,
    fps: c_int,
    bitrate: c_int,
) c_int;
extern fn zync_x264_headers(handle: *anyopaque, nals: *?[*]CodecNal, count: *c_int) c_int;
extern fn zync_x264_encode(
    handle: *anyopaque,
    y: [*]const u8,
    y_stride: c_int,
    u: [*]const u8,
    u_stride: c_int,
    v: [*]const u8,
    v_stride: c_int,
    pts: i64,
    nals: *?[*]CodecNal,
    count: *c_int,
    keyframe: *c_int,
) c_int;
extern fn zync_x264_force_keyframe(handle: *anyopaque) void;
extern fn zync_x264_close(handle: *anyopaque) void;

pub const Error = error{ EncoderFailed, OutOfMemory, InvalidSetup, OutputTooLarge };

pub const Encoded = struct {
    data: []u8,
    keyframe: bool,
};

pub const Encoder = struct {
    allocator: std.mem.Allocator,
    handle: ?*anyopaque = null,
    width: u32,
    height: u32,
    fps: u32,
    /// Set by a viewer that just joined; the next encoded frame is an IDR.
    force_keyframe: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    pub fn init(
        allocator: std.mem.Allocator,
        width: u32,
        height: u32,
        fps: u32,
        bitrate_kbps: u32,
    ) !Encoder {
        var encoder = Encoder{
            .allocator = allocator,
            .width = width,
            .height = height,
            .fps = fps,
        };
        const result = zync_x264_open(
            &encoder.handle,
            @intCast(width),
            @intCast(height),
            @intCast(fps),
            @intCast(bitrate_kbps),
        );
        if (result != 0) {
            return error.EncoderFailed;
        }
        return encoder;
    }

    pub fn deinit(self: *Encoder) void {
        if (self.handle) |handle| {
            zync_x264_close(handle);
            self.handle = null;
        }
    }

    fn copyNals(self: *Encoder, list: [*]CodecNal, count: c_int, want: []const u8) ![]u8 {
        var parts = std.ArrayList([]const u8).empty;
        defer parts.deinit(self.allocator);
        var index: usize = 0;
        while (index < @as(usize, @intCast(count))) : (index += 1) {
            const nal = list[index];
            if (nal.payload_len <= 0 or nal.payload == null) {
                continue;
            }
            const bytes = nal.payload.?[0..@intCast(nal.payload_len)];
            if (want.len > 0) {
                const nal_type: u8 = @intCast(@mod(nal.nal_type, 32));
                _ = std.mem.indexOfScalar(u8, want, nal_type) orelse continue;
            }
            const copy = try self.allocator.dupe(u8, bytes);
            errdefer self.allocator.free(copy);
            try parts.append(self.allocator, copy);
        }
        defer for (parts.items) |part| {
            self.allocator.free(part);
        };
        return annexb.frame(self.allocator, parts.items);
    }

    /// Return the avcC description built from the encoder's SPS and PPS.
    pub fn decoderDescription(self: *Encoder) ![]u8 {
        var list: ?[*]CodecNal = null;
        var count: c_int = 0;
        if (zync_x264_headers(self.handle.?, &list, &count) < 0 or list == null) {
            return error.EncoderFailed;
        }
        const sps = try self.copyNals(list.?, count, &.{7});
        defer self.allocator.free(sps);
        const pps = try self.copyNals(list.?, count, &.{8});
        defer self.allocator.free(pps);
        if (sps.len == 0 or pps.len == 0) {
            return error.InvalidSetup;
        }
        return annexb.description(self.allocator, sps, pps);
    }

    /// Ask for an immediate IDR on the next encoded frame.
    pub fn requestKeyframe(self: *Encoder) void {
        self.force_keyframe.store(true, .release);
    }

    /// Encode one frame directly into `out`. The returned length covers the
    /// length-prefixed slice NALs; no heap allocation happens here.
    pub fn encodeInto(
        self: *Encoder,
        plane: *const Plane,
        pts_us: i64,
        out: []u8,
        keyframe_out: *bool,
    ) !?usize {
        if (self.force_keyframe.swap(false, .acq_rel)) {
            zync_x264_force_keyframe(self.handle.?);
        }
        var list: ?[*]CodecNal = null;
        var count: c_int = 0;
        var keyframe: c_int = 0;
        const result = zync_x264_encode(
            self.handle.?,
            plane.y.ptr,
            @intCast(plane.width),
            plane.u.ptr,
            @intCast(plane.width / 2),
            plane.v.ptr,
            @intCast(plane.width / 2),
            pts_us,
            &list,
            &count,
            &keyframe,
        );
        if (result < 0) {
            return error.EncoderFailed;
        }
        if (count == 0 or list == null) {
            return null;
        }
        var position: usize = 0;
        var index: usize = 0;
        const total: usize = @intCast(count);
        while (index < total) : (index += 1) {
            const nal = list.?[index];
            if (nal.payload_len <= 0 or nal.payload == null) {
                continue;
            }
            const nal_type: u8 = @intCast(@mod(nal.nal_type, 32));
            if (nal_type != 1 and nal_type != 5) {
                continue;
            }
            const length: usize = @intCast(nal.payload_len);
            if (position + length > out.len) {
                return error.OutputTooLarge;
            }
            @memcpy(out[position..][0..length], nal.payload.?[0..length]);
            position += length;
        }
        keyframe_out.* = keyframe != 0;
        return position;
    }
};
