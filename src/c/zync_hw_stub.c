/* Fallback when FFmpeg development headers or libraries are not available at
 * build time. The CPU x264 encoder still works; GPU mode reports unavailable. */
#include <stddef.h>
#include <stdint.h>

#include "zync_hw.h"

struct zync_hw {
    int unused;
};

static const char *unavailable =
    "built without FFmpeg development libraries (install libavcodec-dev, "
    "libavutil-dev, and libswscale-dev)";

const char *zync_hw_last_error(void) {
    return unavailable;
}

const char *zync_hw_backend_name(const struct zync_hw *enc) {
    (void)enc;
    return "none";
}

int zync_hw_open(struct zync_hw **out, int backend,
    uint32_t width, uint32_t height, uint32_t fps, uint32_t bitrate_kbps) {
    (void)backend;
    (void)width;
    (void)height;
    (void)fps;
    (void)bitrate_kbps;
    if (out != NULL) *out = NULL;
    return -1;
}

void zync_hw_close(struct zync_hw *enc) {
    (void)enc;
}

int zync_hw_description(const struct zync_hw *enc,
    uint8_t *out, size_t capacity, size_t *length) {
    (void)enc;
    (void)out;
    (void)capacity;
    if (length != NULL) *length = 0;
    return -1;
}

int zync_hw_encode(struct zync_hw *enc,
    const uint8_t *pixels, uint32_t stride,
    int64_t pts_us, int force_keyframe,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe) {
    (void)enc;
    (void)pixels;
    (void)stride;
    (void)pts_us;
    (void)force_keyframe;
    (void)out;
    (void)out_capacity;
    if (out_length != NULL) *out_length = 0;
    if (keyframe != NULL) *keyframe = 0;
    return -1;
}

int zync_hw_flush(struct zync_hw *enc,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe) {
    (void)enc;
    (void)out;
    (void)out_capacity;
    if (out_length != NULL) *out_length = 0;
    if (keyframe != NULL) *keyframe = 0;
    return -1;
}
