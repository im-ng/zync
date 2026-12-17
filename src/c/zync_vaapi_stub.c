/* Fallback VA-API backend when the VA-API development files are missing. */
#include <stddef.h>
#include <stdint.h>

#include "zync_vaapi.h"

struct zync_vaapi {
    int unused;
};

static const char *unavailable =
    "built without VA-API development libraries (install libva-dev)";

const char *zync_vaapi_last_error(void) {
    return unavailable;
}

const char *zync_vaapi_name(void) {
    return "vaapi";
}

int zync_vaapi_open(struct zync_vaapi **out,
    uint32_t width, uint32_t height, uint32_t fps, uint32_t bitrate_kbps) {
    (void)width;
    (void)height;
    (void)fps;
    (void)bitrate_kbps;
    if (out != NULL) *out = NULL;
    return -1;
}

void zync_vaapi_close(struct zync_vaapi *enc) {
    (void)enc;
}

int zync_vaapi_description(const struct zync_vaapi *enc,
    uint8_t *out, size_t capacity, size_t *out_length) {
    (void)enc;
    (void)out;
    (void)capacity;
    if (out_length != NULL) *out_length = 0;
    return -1;
}

int zync_vaapi_encode(struct zync_vaapi *enc,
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

int zync_vaapi_flush(struct zync_vaapi *enc,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe) {
    (void)enc;
    (void)out;
    (void)out_capacity;
    if (out_length != NULL) *out_length = 0;
    if (keyframe != NULL) *keyframe = 0;
    return 0;
}
