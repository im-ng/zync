#ifndef ZYNC_VP9_H
#define ZYNC_VP9_H

#include <stddef.h>
#include <stdint.h>

struct zync_vp9;

int zync_vp9_open(struct zync_vp9 **out,
    uint32_t width, uint32_t height, uint32_t fps, uint32_t bitrate_kbps);
void zync_vp9_close(struct zync_vp9 *enc);
const char *zync_vp9_last_error(void);

/* Returns 1 with one VP9 frame in `out` (raw bitstream, no container),
 * 0 when no packet is ready yet, or a negative value on error. */
int zync_vp9_encode(struct zync_vp9 *enc,
    const uint8_t *y, int y_stride,
    const uint8_t *u, int u_stride,
    const uint8_t *v, int v_stride,
    int64_t pts_us, int force_keyframe,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe);

#endif
