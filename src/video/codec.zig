const std = @import("std");
const config = @import("../config.zig");
const vp9 = @import("vp9.zig");
const vp8 = @import("vp8.zig");
const openh264 = @import("openh264.zig");
const hw = @import("hw.zig");
const tile = @import("tile.zig");
const Plane = @import("convert.zig").Plane;

/// Video encoder facade. H.264 via OpenH264 software encoding is the default
/// (`--video h264 --gpu cpu`). Hardware H.264 is opt-in: direct VA-API or
/// dynamically loaded NVENC with `--gpu auto`/`vaapi`/`nvenc`. VP9 and VP8 are
/// optional libvpx modes. Zync never falls back between encoders
/// automatically. Tile mode uses changed JPEG tiles instead of a video codec,
/// matching the VNC/SPICE approach.
pub const Encoder = struct {
    allocator: std.mem.Allocator,
    width: u32,
    height: u32,
    fps: u32,
    bitrate_kbps: u32,
    mode: config.GpuMode,
    video_mode: config.VideoMode,
    vp9_encoder: ?vp9.Encoder = null,
    vp8_encoder: ?vp8.Encoder = null,
    openh264_encoder: ?openh264.Encoder = null,
    hw_encoder: ?hw.Encoder = null,
    tile_encoder: ?tile.Encoder = null,
    suspended: bool = false,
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
        var encoder = Encoder{
            .allocator = allocator,
            .width = width,
            .height = height,
            .fps = fps,
            .bitrate_kbps = bitrate_kbps,
            .mode = mode,
            .video_mode = video_mode,
        };
        try encoder.start();
        return encoder;
    }

    fn start(self: *Encoder) !void {
        if (self.video_mode == .tiles) {
            if (tile.Encoder.init(self.width, self.height, 75)) |encoder| {
                std.debug.print("zync: video encoder: {s}\n", .{encoder.backendName()});
                self.tile_encoder = encoder;
                return;
            } else |err| {
                std.debug.print(
                    "zync: tile encoder unavailable ({s})\n",
                    .{tile.lastError()},
                );
                return err;
            }
        }
        if (self.video_mode == .vp9) {
            if (vp9.Encoder.init(self.width, self.height, self.fps, self.bitrate_kbps)) |encoder| {
                std.debug.print("zync: video encoder: vp9 (libvpx)\n", .{});
                self.vp9_encoder = encoder;
                return;
            } else |err| {
                std.debug.print(
                    "zync: VP9 encoder unavailable ({s})\n",
                    .{vp9.lastError()},
                );
                return err;
            }
        }
        if (self.video_mode == .vp8) {
            if (vp8.Encoder.init(self.width, self.height, self.fps, self.bitrate_kbps)) |encoder| {
                std.debug.print("zync: video encoder: vp8 (libvpx)\n", .{});
                self.vp8_encoder = encoder;
                return;
            } else |err| {
                std.debug.print(
                    "zync: VP8 encoder unavailable ({s})\n",
                    .{vp8.lastError()},
                );
                return err;
            }
        }
        if (self.mode == .cpu) {
            if (openh264.Encoder.init(self.width, self.height, self.fps, self.bitrate_kbps)) |encoder| {
                std.debug.print("zync: video encoder: cpu (openh264)\n", .{});
                self.openh264_encoder = encoder;
                return;
            } else |err| {
                std.debug.print(
                    "zync: OpenH264 encoder unavailable ({s})\n",
                    .{openh264.lastError()},
                );
                return err;
            }
        }
        const backend: hw.Backend = switch (self.mode) {
            .auto => .auto,
            .vaapi => .vaapi,
            .nvenc => .nvenc,
            .cpu => unreachable,
        };
        if (hw.Encoder.init(backend, self.width, self.height, self.fps, self.bitrate_kbps)) |encoder| {
            std.debug.print("zync: video encoder: {s} (gpu)\n", .{encoder.backendName()});
            self.hw_encoder = encoder;
            return;
        } else |err| {
            if (self.mode != .auto) {
                std.debug.print("zync: GPU encoder unavailable: {s}\n", .{hw.lastError()});
                return err;
            }
            std.debug.print(
                "zync: GPU encoder unavailable ({s}); refusing to fall back to software H.264 (use --gpu cpu for OpenH264 or --video vp9/vp8 for libvpx)\n",
                .{hw.lastError()},
            );
            return err;
        }
    }

    /// Free the underlying codec/context while no viewer is connected. The
    /// facade and its keyframe atomic stay stable so live connections and
    /// future reconnects keep valid pointers.
    pub fn release(self: *Encoder) void {
        if (self.suspended) return;
        if (self.tile_encoder) |*encoder| {
            encoder.deinit();
            self.tile_encoder = null;
        }
        if (self.hw_encoder) |*encoder| {
            encoder.deinit();
            self.hw_encoder = null;
        }
        if (self.openh264_encoder) |*encoder| {
            encoder.deinit();
            self.openh264_encoder = null;
        }
        if (self.vp9_encoder) |*encoder| {
            encoder.deinit();
            self.vp9_encoder = null;
        }
        if (self.vp8_encoder) |*encoder| {
            encoder.deinit();
            self.vp8_encoder = null;
        }
        self.suspended = true;
    }

    pub fn restart(self: *Encoder) !void {
        if (!self.suspended) return;
        self.start() catch |err| {
            std.debug.print("zync: encoder resume failed: {s}\n", .{@errorName(err)});
            return err;
        };
        self.suspended = false;
    }

    pub fn isSuspended(self: *const Encoder) bool {
        return self.suspended;
    }

    pub fn deinit(self: *Encoder) void {
        self.release();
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
        if (self.vp9_encoder != null) {
            return "vp9 (libvpx)";
        }
        if (self.vp8_encoder != null) {
            return "vp8 (libvpx)";
        }
        if (self.openh264_encoder != null) {
            return "cpu (openh264)";
        }
        if (self.hw_encoder) |encoder| {
            return encoder.backendName();
        }
        return "none";
    }

    pub fn decoderDescription(self: *Encoder) ![]u8 {
        if (self.tile_encoder != null) {
            return self.allocator.alloc(u8, 0);
        }
        if (self.vp9_encoder != null) {
            return self.allocator.alloc(u8, 0);
        }
        if (self.vp8_encoder != null) {
            return self.allocator.alloc(u8, 0);
        }
        if (self.openh264_encoder) |*encoder| {
            return encoder.decoderDescription(self.allocator);
        }
        if (self.hw_encoder) |*encoder| {
            return encoder.decoderDescription(self.allocator);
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
        if (self.vp9_encoder) |*encoder| {
            const force = self.force_keyframe.swap(false, .acq_rel);
            return encoder.encodeInto(plane, pts_us, force, out, keyframe);
        }
        if (self.vp8_encoder) |*encoder| {
            const force = self.force_keyframe.swap(false, .acq_rel);
            return encoder.encodeInto(plane, pts_us, force, out, keyframe);
        }
        if (self.openh264_encoder) |*encoder| {
            const force = self.force_keyframe.swap(false, .acq_rel);
            return encoder.encodeInto(plane, pts_us, force, out, keyframe);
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
