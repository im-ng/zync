/* VP9 encoding through libvpx. Frames arrive as planar I420 from the Zig
 * converter and leave as raw VP9 bitstream packets (no container), which is
 * what WebCodecs' VideoDecoder expects for the vp09 codec string. */
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <vpx/vpx_encoder.h>
#include <vpx/vp8cx.h>

#include "zync_vp9.h"

struct zync_vp9 {
    vpx_codec_ctx_t ctx;
    vpx_codec_enc_cfg_t cfg;
    vpx_image_t image;
    uint32_t width;
    uint32_t height;
    uint32_t fps;
    int initialized;
};

static char last_error[512] = "";

static void set_error(const char *format, ...) {
    va_list args;
    va_start(args, format);
    vsnprintf(last_error, sizeof(last_error), format, args);
    va_end(args);
}

const char *zync_vp9_last_error(void) {
    return last_error;
}

static void set_vpx_error(const char *what, vpx_codec_ctx_t *ctx) {
    const char *message = ctx != NULL ? vpx_codec_error(ctx) : NULL;
    const char *detail = ctx != NULL ? vpx_codec_error_detail(ctx) : NULL;
    if (detail != NULL && detail[0] != '\0') {
        set_error("%s: %s (%s)", what, message ? message : "unknown error", detail);
    } else {
        set_error("%s: %s", what, message ? message : "unknown error");
    }
}

int zync_vp9_open(struct zync_vp9 **out,
    uint32_t width, uint32_t height, uint32_t fps, uint32_t bitrate_kbps) {
    *out = NULL;
    last_error[0] = '\0';
    if (width == 0 || height == 0 || fps == 0 || bitrate_kbps == 0) {
        set_error("invalid VP9 encoder dimensions or rate");
        return -1;
    }
    struct zync_vp9 *enc = calloc(1, sizeof(*enc));
    if (enc == NULL) {
        set_error("out of memory");
        return -1;
    }
    vpx_codec_iface_t *iface = vpx_codec_vp9_cx();
    if (vpx_codec_enc_config_default(iface, &enc->cfg, 0) != VPX_CODEC_OK) {
        set_error("could not load libvpx VP9 default configuration");
        free(enc);
        return -1;
    }

    enc->width = width;
    enc->height = height;
    enc->fps = fps;
    enc->cfg.g_w = width;
    enc->cfg.g_h = height;
    enc->cfg.g_timebase.num = 1;
    enc->cfg.g_timebase.den = 1000000;
    enc->cfg.g_threads = 4;
    enc->cfg.g_profile = 0;
    enc->cfg.g_usage = 0;
    enc->cfg.g_lag_in_frames = 0;
    enc->cfg.g_pass = VPX_RC_ONE_PASS;
    enc->cfg.g_error_resilient = 1;
    enc->cfg.rc_end_usage = VPX_CBR;
    enc->cfg.rc_target_bitrate = bitrate_kbps;
    enc->cfg.rc_min_quantizer = 0;
    enc->cfg.rc_max_quantizer = 36;
    enc->cfg.rc_dropframe_thresh = 0;
    enc->cfg.rc_resize_allowed = 0;
    enc->cfg.kf_mode = VPX_KF_AUTO;
    enc->cfg.kf_min_dist = 0;
    enc->cfg.kf_max_dist = fps * 4;

    vpx_codec_iface_t *encoder_iface = vpx_codec_vp9_cx();
    if (vpx_codec_enc_init(&enc->ctx, encoder_iface, &enc->cfg, 0) != VPX_CODEC_OK) {
        set_vpx_error("could not initialize VP9 encoder", &enc->ctx);
        free(enc);
        return -1;
    }
    enc->initialized = 1;

    /* Realtime screen-content tuning: keep latency low and prefer sharp
     * text/edges over film-like smoothing. Controls are best-effort; some
     * libvpx builds may ignore or reject optional tuning controls. */
    (void)vpx_codec_control(&enc->ctx, VP8E_SET_CPUUSED, 8);
    (void)vpx_codec_control(&enc->ctx, VP9E_SET_TUNE_CONTENT, VP9E_CONTENT_SCREEN);
    (void)vpx_codec_control(&enc->ctx, VP9E_SET_ROW_MT, 1);

    memset(&enc->image, 0, sizeof(enc->image));
    enc->image.fmt = VPX_IMG_FMT_I420;
    enc->image.w = width;
    enc->image.h = height;
    enc->image.d_w = width;
    enc->image.d_h = height;
    enc->image.x_chroma_shift = 1;
    enc->image.y_chroma_shift = 1;
    enc->image.bit_depth = 8;

    *out = enc;
    return 0;
}

void zync_vp9_close(struct zync_vp9 *enc) {
    if (enc == NULL) return;
    if (enc->initialized) {
        vpx_codec_destroy(&enc->ctx);
    }
    free(enc);
}

int zync_vp9_encode(struct zync_vp9 *enc,
    const uint8_t *y, int y_stride,
    const uint8_t *u, int u_stride,
    const uint8_t *v, int v_stride,
    int64_t pts_us, int force_keyframe,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe) {
    *out_length = 0;
    *keyframe = 0;
    if (enc == NULL || y == NULL || u == NULL || v == NULL) return -1;

    enc->image.planes[0] = (unsigned char *)y;
    enc->image.planes[1] = (unsigned char *)u;
    enc->image.planes[2] = (unsigned char *)v;
    enc->image.planes[3] = NULL;
    enc->image.stride[0] = y_stride;
    enc->image.stride[1] = u_stride;
    enc->image.stride[2] = v_stride;
    enc->image.stride[3] = 0;

    vpx_enc_frame_flags_t flags = force_keyframe ? VPX_EFLAG_FORCE_KF : 0;
    unsigned long duration = (unsigned long)(1000000 / enc->fps);
    vpx_codec_err_t result = vpx_codec_encode(
        &enc->ctx,
        &enc->image,
        (vpx_codec_pts_t)pts_us,
        duration,
        flags,
        VPX_DL_REALTIME
    );
    if (result != VPX_CODEC_OK) {
        set_vpx_error("could not encode VP9 frame", &enc->ctx);
        return -1;
    }

    vpx_codec_iter_t iter = NULL;
    size_t total = 0;
    int saw_key = 0;
    for (;;) {
        const vpx_codec_cx_pkt_t *packet = vpx_codec_get_cx_data(&enc->ctx, &iter);
        if (packet == NULL) break;
        if (packet->kind != VPX_CODEC_CX_FRAME_PKT) continue;
        const size_t size = packet->data.frame.sz;
        const size_t offset = total;
        if (size == 0) continue;
        if (offset + size > out_capacity) {
            set_error("VP9 encoded frame is larger than the output buffer");
            return -1;
        }
        memcpy(out + offset, packet->data.frame.buf, size);
        total += size;
        if ((packet->data.frame.flags & VPX_FRAME_IS_KEY) != 0) {
            saw_key = 1;
        }
    }
    if (total == 0) return 0;
    *out_length = total;
    *keyframe = saw_key;
    return 1;
}
