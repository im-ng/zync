/* Fallback when libturbojpeg development files are absent at build time. */
#include <stddef.h>
#include <stdint.h>

#include "zync_tile.h"

struct zync_tile_encoder {
    int unused;
};

static const char *unavailable =
    "built without libturbojpeg (install libturbojpeg0-dev)";

const char *zync_tile_last_error(void) {
    return unavailable;
}

int zync_tile_open(struct zync_tile_encoder **out,
    uint32_t width, uint32_t height, uint32_t quality) {
    (void)width;
    (void)height;
    (void)quality;
    if (out != NULL) *out = NULL;
    return -1;
}

void zync_tile_close(struct zync_tile_encoder *enc) {
    (void)enc;
}

int zync_tile_encode(struct zync_tile_encoder *enc,
    const uint8_t *pixels, uint32_t stride, uint32_t width, uint32_t height,
    int force_full, uint8_t *out, size_t out_capacity, size_t *out_length) {
    (void)enc;
    (void)pixels;
    (void)stride;
    (void)width;
    (void)height;
    (void)force_full;
    (void)out;
    (void)out_capacity;
    if (out_length != NULL) *out_length = 0;
    return -1;
}
