/* x264 has been removed from Zync. This stub keeps the C ABI so the dormant
 * wrapper still links without libx264, but Zync never hooks into or calls it. */
#include <stddef.h>
#include <stdint.h>

#include "zync_x264.h"

struct zync_encoder {
    int unused;
};

int zync_x264_open(struct zync_encoder **out, int width, int height,
    int fps, int bitrate_kbps) {
    (void)width;
    (void)height;
    (void)fps;
    (void)bitrate_kbps;
    if (out != NULL) *out = NULL;
    return -1;
}

int zync_x264_headers(struct zync_encoder *enc,
    struct zync_x264_nal **nals, int *count) {
    (void)enc;
    if (nals != NULL) *nals = NULL;
    if (count != NULL) *count = 0;
    return -1;
}

void zync_x264_force_keyframe(struct zync_encoder *enc) {
    (void)enc;
}

int zync_x264_encode(struct zync_encoder *enc,
    const uint8_t *y, int y_stride,
    const uint8_t *u, int u_stride,
    const uint8_t *v, int v_stride,
    int64_t pts, struct zync_x264_nal **nals, int *count, int *keyframe) {
    (void)enc;
    (void)y;
    (void)y_stride;
    (void)u;
    (void)u_stride;
    (void)v;
    (void)v_stride;
    (void)pts;
    if (nals != NULL) *nals = NULL;
    if (count != NULL) *count = 0;
    if (keyframe != NULL) *keyframe = 0;
    return -1;
}

void zync_x264_close(struct zync_encoder *enc) {
    (void)enc;
}
