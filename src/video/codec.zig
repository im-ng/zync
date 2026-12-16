const std = @import("std");
const config = @import("../config.zig");
const x264 = @import("x264.zig");
const hw = @import("hw.zig");
const tile = @import("tile.zig");
const Plane = @import("convert.zig").Plane;

/// Video encoder facade. It chooses a GPU backend when one is available and
/// falls back to the software x264 encoder otherwise. Tile mode uses changed
/// JPEG tiles instead of a video codec, matching the VNC/SPICE approach.
pub const Encoder = struct {
    allocator: std.mem.Allocator,
    width: u32,
    height: u32,
    fps: u32,
    x264_encoder: ?x264.Encoder = null,
    hw_encoder: ?hw.Encoder = null,
    tile_encoder: ?tile.Encoder = null,
    force_keyframe: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    pub fn init(
        allocator: std.mem.Allocator,
        width: u32,
        height: u32,
        fps: u32,
        bitrate_kbps: u32,
        mode: config.GpuMode,
        video_mode: config.VideoMode,
    ) !Encoder {
        if (video_mode == .tiles) {
            if (tile.Encoder.init(width, height, 75)) |encoder| {
                std.debug.print("zync: video encoder: {s}\n", .{encoder.backendName()});
                return .{
                    .allocator = allocator,
                    .width = width,
                    .height = height,
                    .fps = fps,
                    .tile_encoder = encoder,
                };
            } else |err| {
                std.debug.print(
                    "zync: tile encoder unavailable ({s})\n",
                    .{tile.lastError()},
                );
                return err;
            }
        }
        if (mode != .cpu) {
            const backend: hw.Backend = switch (mode) {
                .auto => .auto,
                .vaapi => .vaapi,
                .nvenc => .nvenc,
                .cpu => unreachable,
            };
            if (hw.Encoder.init(backend, width, height, fps, bitrate_kbps)) |encoder| {
                std.debug.print("zync: video encoder: {s} (gpu)\n", .{encoder.backendName()});
                return .{
                    .allocator = allocator,
                    .width = width,
                    .height = height,
                    .fps = fps,
                    .hw_encoder = encoder,
                };
            } else |err| {
                if (mode != .auto) {
                    std.debug.print("zync: GPU encoder unavailable: {s}\n", .{hw.lastError()});
                    return err;
                }
                std.debug.print(
                    "zync: GPU encoder unavailable ({s}); using CPU x264\n",
                    .{hw.lastError()},
                );
            }
        }
        const encoder = try x264.Encoder.init(allocator, width, height, fps, bitrate_kbps);
        std.debug.print("zync: video encoder: cpu (x264)\n", .{});
        return .{
            .allocator = allocator,
            .width = width,
            .height = height,
            .fps = fps,
            .x264_encoder = encoder,
        };
    }

    pub fn deinit(self: *Encoder) void {
        if (self.tile_encoder) |*encoder| {
            encoder.deinit();
            self.tile_encoder = null;
        }
        if (self.hw_encoder) |*encoder| {
            encoder.deinit();
            self.hw_encoder = null;
        }
        if (self.x264_encoder) |*encoder| {
            encoder.deinit();
            self.x264_encoder = null;
        }
    }

    pub fn isGpu(self: *const Encoder) bool {
        return self.hw_encoder != null;
    }

    pub fn isTile(self: *const Encoder) bool {
        return self.tile_encoder != null;
    }

    pub fn backendName(self: *const Encoder) []const u8 {
        if (self.tile_encoder) |*encoder| {
            return encoder.backendName();
        }
        if (self.hw_encoder) |encoder| {
            return encoder.backendName();
        }
        return "cpu (x264)";
    }

    pub fn decoderDescription(self: *Encoder) ![]u8 {
        if (self.tile_encoder != null) {
            return self.allocator.alloc(u8, 0);
        }
        if (self.hw_encoder) |*encoder| {
            return encoder.decoderDescription(self.allocator);
        }
        if (self.x264_encoder) |*encoder| {
            return encoder.decoderDescription();
        }
        return error.EncoderFailed;
    }

    pub fn encodePlane(
        self: *Encoder,
        plane: *const Plane,
        pts_us: i64,
        out: []u8,
        keyframe: *bool,
    ) !?usize {
        if (self.x264_encoder) |*encoder| {
            if (self.force_keyframe.swap(false, .acq_rel)) {
                encoder.requestKeyframe();
            }
            return encoder.encodeInto(plane, pts_us, out, keyframe);
        }
        return error.EncoderFailed;
    }

    pub fn encodeFrame(
        self: *Encoder,
        pixels: []const u8,
        stride: u32,
        pts_us: i64,
        out: []u8,
        keyframe: *bool,
    ) !?usize {
        if (self.tile_encoder) |*encoder| {
            const force_full = self.force_keyframe.swap(false, .acq_rel);
            if (try encoder.encodeInto(pixels, stride, force_full, out)) |length| {
                keyframe.* = force_full;
                return length;
            }
            return null;
        }
        if (self.hw_encoder) |*encoder| {
            const force = self.force_keyframe.swap(false, .acq_rel);
            return encoder.encodeInto(pixels, stride, pts_us, force, out, keyframe);
        }
        return error.EncoderFailed;
    }
};
