const std = @import("std");
const c = @import("vpx_bindings");
const Plane = @import("convert.zig").Plane;

pub const Codec = enum {
    vp8,
    vp9,
};

pub const Error = error{ EncoderFailed, OutputTooLarge };

const State = struct {
    ctx: c.vpx_codec_ctx_t,
    cfg: c.vpx_codec_enc_cfg_t,
    image: c.vpx_image_t,
    width: u32,
    height: u32,
    fps: u32,
    initialized: bool,
};

var last_error: [512]u8 = undefined;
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
        setErrorSlice("libvpx encoder error");
    }
}

pub fn lastError() []const u8 {
    return last_error[0..last_error_length];
}

fn codecLabel(codec: Codec) []const u8 {
    return switch (codec) {
        .vp8 => "VP8",
        .vp9 => "VP9",
    };
}

fn codecInterface(codec: Codec) ?*const c.vpx_codec_iface_t {
    return switch (codec) {
        .vp8 => c.vpx_codec_vp8_cx(),
        .vp9 => c.vpx_codec_vp9_cx(),
    };
}

pub const Encoder = struct {
    state: ?*State = null,
    codec: Codec,

    pub fn init(
        codec: Codec,
        width: u32,
        height: u32,
        fps: u32,
        bitrate_kbps: u32,
    ) Error!Encoder {
        last_error_length = 0;
        if (width == 0 or height == 0 or fps == 0 or bitrate_kbps == 0) {
            setError("invalid {s} encoder dimensions or rate", .{codecLabel(codec)});
            return error.EncoderFailed;
        }
        const state = std.heap.c_allocator.create(State) catch {
            setError("out of memory", .{});
            return error.EncoderFailed;
        };
        state.* = .{
            .ctx = std.mem.zeroes(c.vpx_codec_ctx_t),
            .cfg = std.mem.zeroes(c.vpx_codec_enc_cfg_t),
            .image = std.mem.zeroes(c.vpx_image_t),
            .width = width,
            .height = height,
            .fps = fps,
            .initialized = false,
        };
        errdefer std.heap.c_allocator.destroy(state);

        const iface = codecInterface(codec);
        if (c.vpx_codec_enc_config_default(iface, &state.cfg, 0) != c.VPX_CODEC_OK) {
            setError("could not load libvpx {s} default configuration", .{codecLabel(codec)});
            return error.EncoderFailed;
        }

        state.cfg.g_w = @intCast(width);
        state.cfg.g_h = @intCast(height);
        state.cfg.g_timebase.num = 1;
        state.cfg.g_timebase.den = 1_000_000;
        state.cfg.g_threads = 4;
        state.cfg.g_profile = 0;
        state.cfg.g_usage = 0;
        state.cfg.g_lag_in_frames = 0;
        state.cfg.g_pass = @intCast(c.VPX_RC_ONE_PASS);
        state.cfg.g_error_resilient = 1;
        state.cfg.rc_end_usage = @intCast(c.VPX_CBR);
        state.cfg.rc_target_bitrate = @intCast(bitrate_kbps);
        state.cfg.rc_min_quantizer = 0;
        state.cfg.rc_max_quantizer = 36;
        state.cfg.rc_dropframe_thresh = 0;
        state.cfg.rc_resize_allowed = 0;
        state.cfg.kf_mode = @intCast(c.VPX_KF_AUTO);
        state.cfg.kf_min_dist = 0;
        state.cfg.kf_max_dist = fps * 4;

        if (c.vpx_codec_enc_init(&state.ctx, iface, &state.cfg, 0) != c.VPX_CODEC_OK) {
            setError("could not initialize {s} encoder: {s}", .{
                codecLabel(codec),
                vpxErrorMessage(&state.ctx),
            });
            return error.EncoderFailed;
        }
        state.initialized = true;
        _ = c.vpx_codec_control_VP8E_SET_CPUUSED(
            &state.ctx,
            c.VP8E_SET_CPUUSED,
            8,
        );
        if (codec == .vp9) {
            // Realtime screen-content tuning: keep latency low and prefer
            // sharp text and edges over film-like smoothing. Controls are
            // best-effort; some libvpx builds may ignore optional tuning.
            _ = c.vpx_codec_control_VP9E_SET_TUNE_CONTENT(
                &state.ctx,
                c.VP9E_SET_TUNE_CONTENT,
                c.VP9E_CONTENT_SCREEN,
            );
            _ = c.vpx_codec_control_VP9E_SET_ROW_MT(
                &state.ctx,
                c.VP9E_SET_ROW_MT,
                1,
            );
        }

        state.image.fmt = @intCast(c.VPX_IMG_FMT_I420);
        state.image.w = @intCast(width);
        state.image.h = @intCast(height);
        state.image.d_w = @intCast(width);
        state.image.d_h = @intCast(height);
        state.image.x_chroma_shift = 1;
        state.image.y_chroma_shift = 1;
        state.image.bit_depth = 8;
        return .{ .state = state, .codec = codec };
    }

    pub fn deinit(self: *Encoder) void {
        if (self.state) |state| {
            if (state.initialized) {
                _ = c.vpx_codec_destroy(&state.ctx);
            }
            std.heap.c_allocator.destroy(state);
            self.state = null;
        }
    }

    pub fn encodeInto(
        self: *Encoder,
        plane: *const Plane,
        pts_us: i64,
        force_keyframe: bool,
        out: []u8,
        keyframe_out: *bool,
    ) Error!?usize {
        keyframe_out.* = false;
        const state = self.state orelse return error.EncoderFailed;

        state.image.planes[0] = plane.y.ptr;
        state.image.planes[1] = plane.u.ptr;
        state.image.planes[2] = plane.v.ptr;
        state.image.planes[3] = null;
        state.image.stride[0] = @intCast(plane.width);
        state.image.stride[1] = @intCast(plane.width / 2);
        state.image.stride[2] = @intCast(plane.width / 2);
        state.image.stride[3] = 0;

        const flags: c.vpx_enc_frame_flags_t = if (force_keyframe)
            @intCast(c.VPX_EFLAG_FORCE_KF)
        else
            0;
        const duration: c_ulong = @intCast(1_000_000 / state.fps);
        const result = c.vpx_codec_encode(
            &state.ctx,
            &state.image,
            pts_us,
            duration,
            flags,
            c.VPX_DL_REALTIME,
        );
        if (result != c.VPX_CODEC_OK) {
            setError("could not encode {s} frame: {s}", .{
                codecLabel(self.codec),
                vpxErrorMessage(&state.ctx),
            });
            return error.EncoderFailed;
        }

        var iter: c.vpx_codec_iter_t = null;
        var total: usize = 0;
        var saw_key = false;
        while (true) {
            const packet = c.vpx_codec_get_cx_data(&state.ctx, &iter);
            if (packet == null) break;
            if (packet.*.kind != @as(c.enum_vpx_codec_cx_pkt_kind, @intCast(c.VPX_CODEC_CX_FRAME_PKT))) {
                continue;
            }
            const size: usize = packet.*.data.frame.sz;
            if (size == 0) continue;
            if (total + size > out.len) {
                setError("{s} encoded frame is larger than the output buffer", .{
                    codecLabel(self.codec),
                });
                return error.OutputTooLarge;
            }
            const buffer = packet.*.data.frame.buf orelse {
                setError("libvpx returned an empty {s} output pointer", .{
                    codecLabel(self.codec),
                });
                return error.EncoderFailed;
            };
            const source: [*]const u8 = @ptrCast(buffer);
            @memcpy(out[total..][0..size], source[0..size]);
            total += size;
            if ((packet.*.data.frame.flags & c.VPX_FRAME_IS_KEY) != 0) {
                saw_key = true;
            }
        }
        if (total == 0) return null;
        keyframe_out.* = saw_key;
        return total;
    }
};

fn vpxErrorMessage(ctx: *const c.vpx_codec_ctx_t) []const u8 {
    const ptr = c.vpx_codec_error(ctx);
    if (ptr == null) return "unknown error";
    return std.mem.span(@as([*:0]const u8, @ptrCast(ptr)));
}
