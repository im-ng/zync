/* x264 settings and calls live in C so Zig never has to lay out the large
 * x264_param_t struct. NAL payloads stay valid only until the next encode,
 * which the Zig caller respects by copying them immediately. */
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include <x264.h>

#include "zync_x264.h"

struct zync_encoder {
    x264_t *handle;
    x264_param_t param;
    x264_picture_t picture;
    int force_idr;
};

int zync_x264_open(struct zync_encoder **out, int width, int height,
    int fps, int bitrate_kbps) {
    *out = NULL;
    struct zync_encoder *enc = calloc(1, sizeof(*enc));
    if (!enc) return -1;

    if (x264_param_default_preset(&enc->param, "veryfast", "zerolatency") < 0) {
        free(enc);
        return -1;
    }
    enc->param.i_width = width;
    enc->param.i_height = height;
    enc->param.i_fps_num = fps;
    enc->param.i_fps_den = 1;
    enc->param.i_timebase_num = 1;
    enc->param.i_timebase_den = 1000000;
    enc->param.rc.i_bitrate = bitrate_kbps;
    /* The compositor only sends a frame when the screen changes, so capture
     * runs at about 1 fps on an idle desktop and 30+ fps while windows move.
     * A bitrate target is spread over the rate the encoder was told about, so
     * ABR handed every frame the same fixed budget and starved the frames that
     * carry a whole-screen change, which showed up as blocking. Constant
     * quality spends bits where the picture needs them; the VBV ceiling keeps
     * a busy moment inside the configured bitrate budget. */
    enc->param.rc.i_rc_method = X264_RC_CRF;
    enc->param.rc.f_rf_constant = 20.0f;
    enc->param.rc.f_rf_constant_max = 28.0f;
    enc->param.rc.i_vbv_max_bitrate = bitrate_kbps;
    enc->param.rc.i_vbv_buffer_size = bitrate_kbps / 2;
    // Inter-coded for quality and CPU: periodic IDRs recover from any loss,
    // and a new viewer can force an IDR through zync_x264_force_keyframe().
    enc->param.i_keyint_max = fps * 4;
    enc->param.i_keyint_min = 1;
    enc->param.i_bframe = 0;
    enc->param.i_scenecut_threshold = 0;
    enc->param.i_threads = 4;
    enc->param.b_annexb = 0; /* length-prefixed NALs: what the browser wants */
    enc->param.b_repeat_headers = 0;
    // Capture is damage-driven: idle desktops send about 1 fps, motion sends
    // up to 60 fps. VFR timestamps let rate control follow that instead of
    // assuming every frame is 1/fps apart.
    enc->param.b_vfr_input = 1;

    if (x264_param_apply_profile(&enc->param, "high") < 0) {
        free(enc);
        return -1;
    }
    enc->handle = x264_encoder_open(&enc->param);
    if (!enc->handle) {
        free(enc);
        return -1;
    }
    x264_picture_init(&enc->picture);
    enc->picture.img.i_csp = X264_CSP_I420;
    enc->picture.img.i_plane = 3;
    enc->picture.img.i_stride[0] = width;
    enc->picture.img.i_stride[1] = width / 2;
    enc->picture.img.i_stride[2] = width / 2;
    *out = enc;
    return 0;
}

int zync_x264_headers(struct zync_encoder *enc,
    struct zync_x264_nal **nals, int *count) {
    return x264_encoder_headers(enc->handle, (x264_nal_t **)nals, count);
}

void zync_x264_force_keyframe(struct zync_encoder *enc) {
    if (enc) enc->force_idr = 1;
}

int zync_x264_encode(struct zync_encoder *enc,
    const uint8_t *y, int y_stride,
    const uint8_t *u, int u_stride,
    const uint8_t *v, int v_stride,
    int64_t pts, struct zync_x264_nal **nals, int *count, int *keyframe) {
    enc->picture.i_type = enc->force_idr ? X264_TYPE_IDR : X264_TYPE_AUTO;
    enc->force_idr = 0;
    enc->picture.i_pts = pts;
    enc->picture.img.plane[0] = (uint8_t *)y;
    enc->picture.img.plane[1] = (uint8_t *)u;
    enc->picture.img.plane[2] = (uint8_t *)v;
    enc->picture.img.i_stride[0] = y_stride;
    enc->picture.img.i_stride[1] = u_stride;
    enc->picture.img.i_stride[2] = v_stride;

    x264_picture_t out;
    x264_picture_init(&out);
    int result = x264_encoder_encode(enc->handle, (x264_nal_t **)nals, count,
        &enc->picture, &out);
    if (result < 0) return result;
    *keyframe = out.b_keyframe;
    return result;
}

void zync_x264_close(struct zync_encoder *enc) {
    if (enc) {
        if (enc->handle) x264_encoder_close(enc->handle);
        free(enc);
    }
}
