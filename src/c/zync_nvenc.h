#ifndef ZYNC_NVENC_H
#define ZYNC_NVENC_H

#include <stddef.h>
#include <stdint.h>

struct zync_nvenc;

int zync_nvenc_open(struct zync_nvenc **out,
    uint32_t width, uint32_t height, uint32_t fps, uint32_t bitrate_kbps);
void zync_nvenc_close(struct zync_nvenc *enc);
const char *zync_nvenc_last_error(void);
const char *zync_nvenc_name(void);
int zync_nvenc_description(const struct zync_nvenc *enc,
    uint8_t *out, size_t capacity, size_t *out_length);
int zync_nvenc_encode(struct zync_nvenc *enc,
    const uint8_t *pixels, uint32_t stride,
    int64_t pts_us, int force_keyframe,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe);
int zync_nvenc_flush(struct zync_nvenc *enc,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe);

#endif
