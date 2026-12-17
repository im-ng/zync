#ifndef ZYNC_VP8_H
#define ZYNC_VP8_H

#include <stddef.h>
#include <stdint.h>

struct zync_vp8;

int zync_vp8_open(struct zync_vp8 **out,
    uint32_t width, uint32_t height, uint32_t fps, uint32_t bitrate_kbps);
void zync_vp8_close(struct zync_vp8 *enc);
const char *zync_vp8_last_error(void);

/* Returns 1 with one raw VP8 frame in `out`, 0 when no packet is ready yet,
 * or a negative value on error. */
int zync_vp8_encode(struct zync_vp8 *enc,
    const uint8_t *y, int y_stride,
    const uint8_t *u, int u_stride,
    const uint8_t *v, int v_stride,
    int64_t pts_us, int force_keyframe,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe);

#endif
