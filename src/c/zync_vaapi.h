#ifndef ZYNC_VAAPI_H
#define ZYNC_VAAPI_H

#include <stddef.h>
#include <stdint.h>

struct zync_vaapi;

int zync_vaapi_open(struct zync_vaapi **out,
    uint32_t width, uint32_t height, uint32_t fps, uint32_t bitrate_kbps);
void zync_vaapi_close(struct zync_vaapi *enc);
const char *zync_vaapi_last_error(void);
const char *zync_vaapi_name(void);
int zync_vaapi_description(const struct zync_vaapi *enc,
    uint8_t *out, size_t capacity, size_t *out_length);
int zync_vaapi_encode(struct zync_vaapi *enc,
    const uint8_t *pixels, uint32_t stride,
    int64_t pts_us, int force_keyframe,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe);
int zync_vaapi_flush(struct zync_vaapi *enc,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe);

#endif
