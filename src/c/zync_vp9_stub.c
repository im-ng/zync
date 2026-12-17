/* Fallback when libvpx development headers or libraries are not available at
 * build time. VP9 mode reports unavailable; H.264 and tile paths still work. */
#include <stddef.h>
#include <stdint.h>

#include "zync_vp9.h"

struct zync_vp9 {
    int unused;
};

static const char *unavailable =
    "built without libvpx development libraries (install libvpx-dev)";

const char *zync_vp9_last_error(void) {
    return unavailable;
}

int zync_vp9_open(struct zync_vp9 **out,
    uint32_t width, uint32_t height, uint32_t fps, uint32_t bitrate_kbps) {
    (void)width;
    (void)height;
    (void)fps;
    (void)bitrate_kbps;
    if (out != NULL) *out = NULL;
    return -1;
}

void zync_vp9_close(struct zync_vp9 *enc) {
    (void)enc;
}

int zync_vp9_encode(struct zync_vp9 *enc,
    const uint8_t *y, int y_stride,
    const uint8_t *u, int u_stride,
    const uint8_t *v, int v_stride,
    int64_t pts_us, int force_keyframe,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe) {
    (void)enc;
    (void)y;
    (void)y_stride;
    (void)u;
    (void)u_stride;
    (void)v;
    (void)v_stride;
    (void)pts_us;
    (void)force_keyframe;
    (void)out;
    (void)out_capacity;
    if (out_length != NULL) *out_length = 0;
    if (keyframe != NULL) *keyframe = 0;
    return -1;
}
