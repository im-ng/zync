#ifndef ZYNC_HW_H
#define ZYNC_HW_H

#include <stddef.h>
#include <stdint.h>

struct zync_hw;

enum zync_hw_backend {
    ZYNC_HW_AUTO = 0,
    ZYNC_HW_VAAPI = 1,
    ZYNC_HW_NVENC = 2,
};

int zync_hw_open(struct zync_hw **out, int backend,
    uint32_t width, uint32_t height, uint32_t fps, uint32_t bitrate_kbps);
void zync_hw_close(struct zync_hw *enc);
const char *zync_hw_backend_name(const struct zync_hw *enc);
const char *zync_hw_last_error(void);
int zync_hw_description(const struct zync_hw *enc,
    uint8_t *out, size_t capacity, size_t *length);
/* Returns 1 with one encoded frame, 0 when no packet is ready yet, or a
 * negative value on error. */
int zync_hw_encode(struct zync_hw *enc,
    const uint8_t *pixels, uint32_t stride,
    int64_t pts_us, int force_keyframe,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe);
int zync_hw_flush(struct zync_hw *enc,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe);

#endif
