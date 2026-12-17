/* Fallback when OpenH264 development headers or libraries are not available
 * at build time. VP9/VP8 and the optional GPU H.264 path still work; CPU
 * OpenH264 reports unavailable. */
#include <stddef.h>
#include <stdint.h>

#include "zync_openh264.h"

struct zync_openh264 {
    int unused;
};

static const char *unavailable =
    "built without OpenH264 development libraries (install libopenh264-dev)";

const char *zync_openh264_last_error(void) {
    return unavailable;
}

int zync_openh264_open(struct zync_openh264 **out,
    uint32_t width, uint32_t height, uint32_t fps, uint32_t bitrate_kbps) {
    (void)width;
    (void)height;
    (void)fps;
    (void)bitrate_kbps;
    if (out != NULL) *out = NULL;
    return -1;
}

void zync_openh264_close(struct zync_openh264 *enc) {
    (void)enc;
}

int zync_openh264_description(const struct zync_openh264 *enc,
    uint8_t *out, size_t capacity, size_t *out_length) {
    (void)enc;
    (void)out;
    (void)capacity;
    if (out_length != NULL) *out_length = 0;
    return -1;
}

int zync_openh264_encode(struct zync_openh264 *enc,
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
